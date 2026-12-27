import Foundation
import Testing
import HushCore

@Suite struct ProgramBookTests {
    private let claude = Signer.team(identifier: "com.example.claude", team: "AAAAAAAAAA")
    private let sync = Script.file("/me/work/sync.js")
    private let deploy = Script.file("/me/work/deploy.sh")

    private let bun = Signer.team(identifier: "bun", team: "7FRXF46ZSN")
    private let zsh = Signer.apple(identifier: "com.apple.zsh")

    private func hash(_ byte: UInt8) -> Signer { .adHoc(hash: Data(repeating: byte, count: 20)) }

    private func host(_ script: Script, _ signer: Signer? = nil) -> Hop.Role { .host(script, signer: signer ?? bun) }

    private func hop(_ pid: Int32, _ role: Hop.Role) -> Hop { Hop(process: ProcessStamp(pid: pid, started: UInt64(pid) * 10), role: role) }

    private func caller(_ roles: Hop.Role...) throws -> Caller {
        try #require(Caller(chain: roles.enumerated().map { hop(Int32($0 + 10), $1) }))
    }

    private var claudeApp: Hop.Role { .program(signer: claude, name: "Claude Code", maker: "Anthropic PBC") }

    @Test func theNearestRealProgramDrivesPastHostsShellsAndAppleTools() throws {
        let read = try caller(host(sync), .tool, host(.inline), claudeApp, .unread)
        #expect(read.driver == .program(claude))
        #expect(read.script == sync)
        #expect(read.maker == "Anthropic PBC")
        #expect(read.title == "sync.js, run by Claude Code")
        #expect(read.storable)
        #expect(read.processes.map(\.pid) == [10, 11, 12, 13, 14])
    }

    @Test func aProgramThatConnectsItselfIsTheDriverWithNoScript() throws {
        let read = try caller(claudeApp, host(sync), .program(signer: hash(1), name: "Term", maker: nil))
        #expect(read.driver == .program(claude))
        #expect(read.script == nil)
        #expect(read.title == "Claude Code")
        #expect(read.storable)
    }

    @Test(arguments: [Hop.Role.closed(name: "login"), nil])
    func withNoAppAboveTheOutermostScriptDrives(_ end: Hop.Role?) throws {
        let shell = host(.inline, zsh)
        let read = try #require(Caller(chain: ([host(.agent), host(sync), shell, host(deploy, zsh), shell] + (end.map { [$0] } ?? [])).map { hop(1, $0) }))
        #expect(read.driver == .script(deploy, host: zsh))
        #expect(read.script == .agent)
        #expect(read.host == bun)
        #expect(read.title == "deploy.sh")
        #expect(read.maker == nil)
        #expect(read.storable)
        #expect(read.processes.count == 5)
    }

    @Test func aRootOrUnreadableProcessHidesTheProgramAboveIt() throws {
        let read = try caller(host(sync), .closed(name: "login"), claudeApp)
        #expect(read.driver == .script(sync, host: bun))
        #expect(read.title == "sync.js")
    }

    @Test func codeWithNoFileIsNeverStored() throws {
        let run = try caller(host(.inline), claudeApp)
        #expect(run.title == "Code run by Claude Code")
        #expect(!run.storable)
        // An Apple tool like nc runs whatever its caller typed.
        let tool = try caller(.tool, claudeApp)
        #expect(tool.title == run.title)
        #expect(!tool.storable)
        let alone = try caller(host(.inline), .closed(name: "login"))
        #expect(alone.driver == nil)
        #expect(alone.title == "Code with no file")
        #expect(!alone.storable)
    }

    @Test func aProgramHushCouldNotProveKeepsItsNameAndIsNeverStored() throws {
        let read = try caller(host(sync), .program(signer: nil, name: "Gone", maker: nil), claudeApp)
        #expect(read.driver == nil)
        #expect(read.title == "sync.js, run by Gone")
        #expect(!read.storable)
        #expect(try caller(.closed(name: "backupd")).title == "backupd")
        #expect(Caller(chain: []) == nil)
    }

    @Test func aStoredAnswerFitsTheSameSignerAndScriptOnly() throws {
        var book = ProgramBook()
        let claudeSync = try caller(host(sync), claudeApp)
        #expect(book.answer(for: claudeSync) == nil)
        book.record(claudeSync, allowed: true)
        // Nothing of the version is stored, so a new one with the same signer passes.
        #expect(book.answer(for: try caller(host(sync), .tool, .program(signer: claude, name: "Claude Code 3", maker: nil)))?.allowed == true)
        #expect(book.answer(for: try caller(host(sync), .program(signer: .team(identifier: "com.example.claude", team: "BBBBBBBBBB"), name: "Claude Code", maker: nil))) == nil)
        #expect(book.answer(for: try caller(host(.file("/me/other/sync.js")), claudeApp)) == nil)
        #expect(book.answer(for: try caller(host(.agent), claudeApp)) == nil)
        #expect(book.answer(for: try caller(claudeApp)) == nil)

        book.record(try caller(.program(signer: hash(1), name: "Foo", maker: nil)), allowed: true)
        #expect(book.answer(for: try caller(.program(signer: hash(2), name: "Foo", maker: nil))) == nil)
        #expect(book.programs.map(\.id) == ["p1", "p2"])
    }

    @Test func aStoredAnswerFitsOneHostSignerOnly() throws {
        let node = Signer.team(identifier: "node", team: "HX7739G8FX")
        for chain in [[host(.agent), claudeApp], [host(sync)], [host(.agent), host(deploy, zsh)]] {
            var book = ProgramBook()
            let asked = try #require(Caller(chain: chain.map { hop(1, $0) }))
            book.record(asked, allowed: true)
            #expect(book.answer(for: asked)?.allowed == true)
            for index in chain.indices {
                guard case .host(let script, _) = chain[index] else { continue }
                var swapped = chain
                swapped[index] = host(script, node)
                let other = try #require(Caller(chain: swapped.map { hop(1, $0) }))
                #expect(book.answer(for: other) == nil)
                book.record(other, allowed: false)
                #expect(book.answer(for: asked)?.allowed == true)
            }
        }
    }

    @Test func aSecondAnswerReplacesTheFirstAndCodeWithNoFileIsLeftOut() throws {
        var book = ProgramBook()
        book.record(try caller(host(.agent), claudeApp), allowed: true)
        book.record(try caller(host(.agent), claudeApp), allowed: false)
        book.record(try caller(host(.inline), claudeApp), allowed: true)
        #expect(book.programs.map(\.allowed) == [false])
    }

    @Test func noTwoRowsReadTheSame() throws {
        let foo = { (byte: UInt8, maker: String?) in Hop.Role.program(signer: self.hash(byte), name: "Foo", maker: maker) }
        let other = Script.file("/me/old/sync.js")
        var book = ProgramBook()
        for chain in [
            [host(.agent), claudeApp], [claudeApp], [host(sync), claudeApp], [host(other), claudeApp],
            [host(deploy)], [host(.agent), host(deploy)],
            [foo(1, "A Co")], [foo(2, "B Co")], [foo(3, nil)], [foo(4, nil)],
            [host(.module("http.server", folder: "/srv")), claudeApp],
            [host(.file("/me/a.js")), claudeApp], [host(.file("/me/a.js"), .team(identifier: "node", team: "HX7739G8FX")), claudeApp],
        ] as [[Hop.Role]] { book.record(try #require(Caller(chain: chain.map { hop(1, $0) })), allowed: true) }
        let rows = book.rowNames(home: "/me")
        #expect(book.programs.map { rows[$0.id] } == [
            "Claude Code", "Claude Code, directly", "sync.js, run by Claude Code, in ~/work", "sync.js, run by Claude Code, in ~/old",
            "deploy.sh", "deploy.sh, through Hush's agent",
            "Foo, directly, made by A Co", "Foo, directly, made by B Co", "Foo, directly", "Foo, directly, 2",
            "http.server, run by Claude Code",
            "a.js, run by Claude Code, in ~, with bun", "a.js, run by Claude Code, in ~, with node",
        ])
        #expect(Set(rows.values).count == book.programs.count)
    }

    @Test func aNameCannotBreakItsLineOrTurnItsTextAround() throws {
        let read = try caller(.program(signer: hash(1), name: " Foo\n\u{202E}Bar\u{0007} ", maker: "A\nB"))
        #expect(read.title == "Foo Bar")
        #expect(read.maker == "A B")
        #expect(Script.file("/x/a\nb.js").name == "a b.js")
    }

    private func file(_ text: String?) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "programs-\(UUID().uuidString).json")
        if let text { try Data(text.utf8).write(to: url) }
        return url
    }

    @Test func theFileKeepsEveryKindOfDriverAndScript() throws {
        var book = ProgramBook()
        for chain in [
            [host(.agent), claudeApp], [.program(signer: .apple(identifier: "com.example.xcode"), name: "Xcode", maker: nil)],
            [host(.module("http.server", folder: "/srv")), .program(signer: hash(7), name: "Foo", maker: nil)],
            [host(.agent), host(deploy, zsh)],
        ] as [[Hop.Role]] { book.record(try #require(Caller(chain: chain.map { hop(1, $0) })), allowed: true) }
        let url = try file(nil)
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONFile.write(book, to: url)
        #expect(try ProgramBook.read(from: url) == book)
    }

    @Test func aMissingFileIsAnEmptyListAndAnyOtherTroubleThrows() throws {
        #expect(try ProgramBook.read(from: file(nil)) == nil)
        let driver = #""identifier": "a", "team": "T""#
        func book(_ version: Int, _ driver: String, host: String? = nil) -> String {
            #"{"version": \#(version), "programs": [{"id": "p1", "name": "A", "driver": {\#(driver)}, \#(host.map { #""host": {\#($0)}, "# } ?? "")"allowed": true}]}"#
        }
        func named(_ length: Int) -> String { #""identifier": "\#(String(repeating: "a", count: length))", "team": "T""# }
        let good = try file(book(1, named(255), host: named(255)))
        #expect(try ProgramBook.read(from: good)?.programs.count == 1)
        // The signer check crashes on a very long name or a NUL, so a file that holds one is refused whole.
        for text in ["not json", book(2, driver), book(1, named(0)), book(1, named(256)), book(1, driver, host: named(256)),
                     book(1, #""identifier": "a\u0000", "team": "T""#), book(1, #""script": {"file": "/a.js"}"#),
                     book(1, #""hash": "00ff""#), book(1, #""identifier": "a""#), book(1, "")] {
            let url = try file(text)
            #expect(throws: (any Error).self) { try ProgramBook.read(from: url) }
            #expect(try String(contentsOf: url, encoding: .utf8) == text)
            try FileManager.default.removeItem(at: url)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: good.path)
        #expect(throws: (any Error).self) { try ProgramBook.read(from: good) }
        try FileManager.default.removeItem(at: good)
    }
}
