import Foundation
import Testing
import HushCore

@Suite struct SiteAnswersTests {
    private let site = "https://example.com"

    @Test func aKindWithNoAnswerAsks() {
        let answers = SiteAnswers()
        #expect(answers.verdict(for: [.location], at: site) == .ask([.location]))
    }

    @Test func anAllowCoversItsKindAndNoOther() {
        var answers = SiteAnswers()
        answers.keep(.allow, for: [.camera], at: site)
        #expect(answers.verdict(for: [.camera], at: site) == .allow)
        #expect(answers.verdict(for: [.microphone], at: site) == .ask([.microphone]))
        #expect(answers.verdict(for: [.camera, .microphone], at: site) == .ask([.microphone]))
    }

    @Test func aDenyOfOneKindDeniesTheWholeAsk() {
        var answers = SiteAnswers()
        answers.keep(.allow, for: [.camera], at: site)
        answers.keep(.deny, for: [.microphone], at: site)
        #expect(answers.verdict(for: [.camera, .microphone], at: site) == .deny)
        #expect(answers.verdict(for: [.microphone, .location], at: site) == .deny)
        #expect(answers.verdict(for: [.camera], at: site) == .allow)
    }

    @Test func aNewAnswerReplacesTheOldOne() {
        var answers = SiteAnswers()
        answers.keep(.deny, for: [.popups], at: site)
        answers.keep(.allow, for: [.popups], at: site)
        #expect(answers.verdict(for: [.popups], at: site) == .allow)
    }

    @Test func anAnswerBelongsToOneSchemeHostAndPort() {
        var answers = SiteAnswers()
        answers.keep(.allow, for: [.location], at: site)
        for other in ["http://example.com", "https://www.example.com", "https://example.com:8443", "https://example.org"] {
            #expect(answers.verdict(for: [.location], at: other) == .ask([.location]))
        }
    }

    @Test func eachSitesKeptAnswerForOneKindReadsAsABoolean() {
        var answers = SiteAnswers(sites: ["https://odd.example": ["notifications": "maybe"]])
        answers.keep(.allow, for: [.notifications], at: site)
        answers.keep(.deny, for: [.notifications], at: "http://localhost:8080")
        answers.keep(.allow, for: [.location], at: "https://map.example")
        #expect(answers.answers(for: .notifications) == [site: true, "http://localhost:8080": false])
    }

    @Test func aPageWithNoOriginAlwaysAsks() {
        let answers = SiteAnswers(sites: ["": ["location": "allow"]])
        #expect(answers.verdict(for: [.location], at: nil) == .ask([.location]))
    }

    @Test func anOriginIsLowercaseAndLeavesOutTheDefaultPort() {
        #expect(SiteAnswers.origin(of: URL(string: "HTTPS://Example.COM:443/a?b#c")!) == "https://example.com")
        #expect(SiteAnswers.origin(of: URL(string: "http://localhost:80/")!) == "http://localhost")
        #expect(SiteAnswers.origin(of: URL(string: "http://localhost:8080/pops")!) == "http://localhost:8080")
        #expect(SiteAnswers.origin(of: URL(string: "https://example.com:80/")!) == "https://example.com:80")
        #expect(SiteAnswers.origin(scheme: "http", host: "127.0.0.1", port: 0) == "http://127.0.0.1")
        #expect(SiteAnswers.origin(scheme: "https", host: "example.com", port: nil) == "https://example.com")
    }

    @Test func anIPv6OriginKeepsItsBrackets() {
        #expect(SiteAnswers.origin(of: URL(string: "http://[::1]:8080/notes")!) == "http://[::1]:8080")
        #expect(SiteAnswers.origin(of: URL(string: "http://[::1]/")!) == "http://[::1]")
        #expect(SiteAnswers.origin(scheme: "http", host: "[::1]", port: 8080) == "http://[::1]:8080")
        #expect(SiteAnswers.origin(scheme: "https", host: "::1", port: 443) == "https://[::1]")
        #expect(SiteAnswers.origin(scheme: "http", host: "FE80::1", port: nil) == "http://[fe80::1]")
    }

    @Test func aPageWithNoHostHasNoOrigin() {
        #expect(SiteAnswers.origin(of: URL(string: "data:text/html,hi")!) == nil)
        #expect(SiteAnswers.origin(of: URL(string: "about:blank")!) == nil)
        #expect(SiteAnswers.origin(of: URL(fileURLWithPath: "/tmp/page.html")) == nil)
        #expect(SiteAnswers.origin(scheme: "", host: "example.com", port: nil) == nil)
    }

    @Test func aResetForgetsOneSiteAndCountsItsAnswers() {
        var answers = SiteAnswers()
        answers.keep(.deny, for: [.location], at: site)
        answers.keep(.allow, for: [.popups, .camera], at: site)
        answers.keep(.allow, for: [.popups], at: "http://localhost:8080")
        #expect(answers.reset(site) == 3)
        #expect(answers.reset(site) == 0)
        #expect(answers.verdict(for: [.location], at: site) == .ask([.location]))
        #expect(answers.verdict(for: [.popups], at: "http://localhost:8080") == .allow)
        #expect(answers.sites.keys.sorted() == ["http://localhost:8080"])
    }

    @Test func anAnswerThisHushCannotReadAsksAndStaysInTheFile() throws {
        let newer = #"{"sites":{"https://example.com":{"location":"once","bluetooth":"allow","camera":"deny"}}}"#
        var answers = try JSONDecoder().decode(SiteAnswers.self, from: Data(newer.utf8))
        #expect(answers.verdict(for: [.location], at: site) == .ask([.location]))
        #expect(answers.verdict(for: [.camera], at: site) == .deny)
        answers.keep(.allow, for: [.popups], at: site)
        let kept = try JSONDecoder().decode(SiteAnswers.self, from: JSONEncoder().encode(answers))
        #expect(kept.sites[site] == ["location": "once", "bluetooth": "allow", "camera": "deny", "pop-ups": "allow"])
        #expect(answers.reset(site) == 4)
    }

    @Test func theFileRoundTrips() throws {
        let file = try folder().appending(path: "permissions.json")
        var answers = SiteAnswers()
        answers.keep(.deny, for: [.location], at: site)
        answers.keep(.allow, for: [.popups], at: "http://localhost:8080")
        try answers.write(to: file)
        let read = SiteAnswers.read(file)
        #expect(read.answers == answers)
        #expect(read.aside == nil)
    }

    @Test func noFileReadsAsNoAnswers() throws {
        let read = SiteAnswers.read(try folder().appending(path: "permissions.json"))
        #expect(read.answers == SiteAnswers())
        #expect(read.aside == nil)
    }

    @Test func anUnreadableFileMovesAsideAndReadsAsNoAnswers() throws {
        let dir = try folder()
        let file = dir.appending(path: "permissions.json")
        let aside = dir.appending(path: "permissions.broken.json")
        try Data("an older broken file".utf8).write(to: aside)
        try Data(#"{"sites":["https://example.com"]}"#.utf8).write(to: file)
        let read = SiteAnswers.read(file)
        #expect(read.answers == SiteAnswers())
        #expect(read.aside == aside)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try String(contentsOf: aside, encoding: .utf8) == #"{"sites":["https://example.com"]}"#)
    }

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "hushcore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
