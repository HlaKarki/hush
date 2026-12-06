import Foundation
import Testing
import HushCore

@Suite struct BoostListTests {
    @Test func aBoostIsSavedPerSiteWithoutWww() {
        var list = BoostList()
        list.set("h1 { color: red }", js: "", on: true, for: "www.Example.com")
        #expect(list.sites == ["example.com": .init(css: "h1 { color: red }", on: true)])
        #expect(list.css(for: "example.com") == "h1 { color: red }")
        #expect(list.css(for: "news.example.com") == nil)
    }

    @Test func offKeepsTheCSSButAppliesNone() {
        var list = BoostList()
        list.set("p { margin: 0 }", js: "", on: false, for: "example.com")
        #expect(list.boost(for: "example.com") == .init(css: "p { margin: 0 }", on: false))
        #expect(list.css(for: "example.com") == nil)
        list.set("p { margin: 0 }", js: "", on: true, for: "example.com")
        #expect(list.css(for: "example.com") == "p { margin: 0 }")
    }

    @Test func blankCSSDropsTheSite() {
        var list = BoostList(sites: ["example.com": .init(css: "a {}", on: true), "other.org": .init(css: "b {}", on: true)])
        list.set(" \n\t", js: "  ", on: true, for: "example.com")
        #expect(list.sites == ["other.org": .init(css: "b {}", on: true)])
    }

    @Test func aHostWithNoSiteKeepsNothing() {
        var list = BoostList()
        list.set("a {}", js: "x()", on: true, for: "  ")
        #expect(list.sites.isEmpty)
        #expect(list.boost(for: "") == nil)
    }

    @Test func aScriptSavesBesideTheCSSAndRunsOnlyWhileOn() {
        var list = BoostList()
        list.set("a {}", js: "document.title = 'Inbox'", on: true, for: "mail.example.com")
        #expect(list.sites == ["mail.example.com": .init(css: "a {}", js: "document.title = 'Inbox'", on: true)])
        #expect(list.js(for: "mail.example.com") == "document.title = 'Inbox'")
        list.set("a {}", js: "document.title = 'Inbox'", on: false, for: "mail.example.com")
        #expect(list.js(for: "mail.example.com") == nil)
        #expect(list.boost(for: "mail.example.com")?.js == "document.title = 'Inbox'")
    }

    @Test func aScriptAloneKeepsTheSiteAndABlankOneIsNil() throws {
        var list = BoostList()
        list.set("  ", js: "skip()", on: true, for: "example.com")
        #expect(list.sites == ["example.com": .init(css: "  ", js: "skip()", on: true)])
        #expect(list.css(for: "example.com") == nil)
        list.set("a {}", js: " \n", on: true, for: "example.com")
        #expect(list.sites == ["example.com": .init(css: "a {}", on: true)])
        #expect(list.js(for: "example.com") == nil)
        let json = String(decoding: try JSONEncoder().encode(list), as: UTF8.self)
        #expect(!json.contains("js"))
    }

    @Test func aFileFromBeforeScriptsStillReads() throws {
        let old = #"{"sites":{"example.com":{"css":"a {}","on":true}}}"#
        let list = try JSONDecoder().decode(BoostList.self, from: Data(old.utf8))
        #expect(list.sites == ["example.com": .init(css: "a {}", on: true)])
        #expect(list.js(for: "example.com") == nil)
    }

    @Test func theListRoundTripsThroughJSON() throws {
        let list = BoostList(sites: ["example.com": .init(css: "a { color: red }", js: "go()", on: false)])
        let data = try JSONEncoder().encode(list)
        #expect(try JSONDecoder().decode(BoostList.self, from: data) == list)
    }
}
