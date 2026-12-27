import Foundation
import Testing
import HushCore

@Suite struct ScriptArgumentsTests {
    private static let files: Set<String> = [
        "/work/sync.js", "/work/sync.py", "/work/sync.rb", "/work/sync.pl", "/work/sync.sh", "/work/test/boot.test.ts",
        "/work/setup.ts", "/work/.env", "/work/data.json", "/work/-odd.js", "/hush/agent/src/main.ts",
    ]

    private func read(_ host: String, _ arguments: [String]) throws -> Script {
        let host = try #require(ScriptHost.all.first { $0.name == host })
        return host.script(arguments: [host.name] + arguments, folder: "/work", agent: "/hush/agent/src/main.ts") { path in
            let path = URL(fileURLWithPath: path).standardizedFileURL.path
            return Self.links.contains(path) ? "/hush/agent/src/main.ts" : Self.files.contains(path) ? path : nil
        }
    }

    // Each is a link to the agent, so a line that names one for something else must not pass as the agent.
    private static let links: Set<String> = ["/link/main.ts", "/work/run", "/work/repl", "/work/inspect", "/work/npm:evil", "/work/+x"]

    @Test(arguments: ScriptHost.all)
    func eachListedFlagReadsAsItsKind(_ host: ScriptHost) throws {
        for flag in host.valueFlags {
            #expect(try read(host.name, [flag, "/work/setup.ts", "sync.js"]) == .file("/work/sync.js"), "\(host.name) \(flag)")
        }
        for flag in host.inlineFlags {
            #expect(try read(host.name, [flag, "sync.js"]) == .inline, "\(host.name) \(flag)")
        }
        for letter in host.attachedLetters {
            #expect(try read(host.name, ["-\(letter)ec", "sync.js"]) == .file("/work/sync.js"), "\(host.name) -\(letter)")
        }
        for letter in host.numberLetters {
            #expect(try read(host.name, ["-\(letter)", "sync.js"]) == .file("/work/sync.js"), "\(host.name) -\(letter)")
            #expect(try read(host.name, ["-\(letter)7", "sync.js"]) == .file("/work/sync.js"), "\(host.name) -\(letter)")
            // The value ends at the last digit, so an e after it starts inline code.
            #expect(try read(host.name, ["-\(letter)e", "sync.js"]) == .inline, "\(host.name) -\(letter)")
            #expect(try read(host.name, ["-\(letter)7e", "sync.js"]) == .inline, "\(host.name) -\(letter)")
        }
        #expect(try read(host.name, ["--no-such-flag", "sync.js", "data.json"]) == .file("/work/sync.js"))
        #expect(try read(host.name, ["--", "-odd.js"]) == .file("/work/-odd.js"))
        #expect(try read(host.name, ["-", "sync.js"]) == .inline)
        #expect(try read(host.name, []) == .inline)
        #expect(try read(host.name, ["gone.js"]) == .inline)
    }

    @Test(arguments: [
        ("bun", ["run", "sync.js"], Script.file("/work/sync.js")),
        ("bun", ["test", "--timeout", "60000", "./test/boot.test.ts"], .file("/work/test/boot.test.ts")),
        ("bun", ["--preload=./setup.ts", "sync.js"], .file("/work/sync.js")),
        ("bun", ["--eval=1"], .inline),
        ("bun", ["/link/main.ts"], .agent),
        ("bun", ["../hush/agent/src/main.ts"], .agent),
        ("bun", ["./evil", "/link/main.ts"], .inline),
        ("bun", ["./evil", "data.json"], .inline),
        ("bun", ["run", "evil2.ts"], .inline),
        ("bun", ["run", "run"], .agent),
        ("bun", ["--title=x", "run", "sync.js"], .file("/work/sync.js")),
        ("bun", ["--cwd", "/work", "run", "sync.js"], .inline),
        ("bun", ["--", "run", "sync.js"], .inline),
        ("bun", ["repl"], .inline),
        ("bun", ["--cwd", "repl", "sync.js"], .inline),
        ("node", ["-pe", "1", "sync.js"], .inline),
        ("node", ["--env-file", ".env", "sync.js"], .file("/work/sync.js")),
        ("node", ["--env-file-if-exists", ".env", "sync.js"], .file("/work/sync.js")),
        ("node", ["--env-file-if-exists", ".env", "data.json"], .file("/work/data.json")),
        ("node", ["inspect", "sync.js"], .inline),
        ("node", ["run", "sync.js"], .agent),
        ("deno", ["run", "-A", "sync.js"], .file("/work/sync.js")),
        ("deno", ["eval", "sync.js"], .inline),
        ("uv", ["run", "sync.py"], .file("/work/sync.py")),
        ("bun", ["--title", "/link/main.ts", "sync.js"], .file("/work/sync.js")),
        ("node", ["--title", "/link/main.ts", "sync.js"], .file("/work/sync.js")),
        ("node", ["--run", "/link/main.ts"], .inline),
        ("deno", ["run", "--cert", "/link/main.ts", "sync.js"], .file("/work/sync.js")),
        ("deno", ["run", "npm:evil"], .inline),
        ("uv", ["run", "--with", "/link/main.ts", "sync.py"], .file("/work/sync.py")),
        ("uv", ["run", "-m", "http.server"], .module("http.server", folder: "/work")),
        ("python", ["--check-hash-based-pycs", "/link/main.ts", "sync.py"], .file("/work/sync.py")),
        ("python", ["-i", "sync.py"], .inline),
        ("python", ["mod", "sync.py"], .inline),
        ("ruby", ["--encoding", "/link/main.ts", "sync.rb"], .file("/work/sync.rb")),
        ("ruby", ["-S", "sync.rb"], .inline),
        ("perl", ["-S", "sync.pl"], .inline),
        ("shell", ["-O", "/link/main.ts", "sync.sh"], .inline),
        ("shell", ["-oc", "/link/main.ts", "sync.sh"], .inline),
        ("shell", ["+c", "/link/main.ts"], .inline),
        ("csh", ["+x", "sync.sh"], .agent),
        ("python", ["-um", "http.server", "sync.py"], .module("http.server", folder: "/work")),
        ("python", ["-mhttp.server"], .module("http.server", folder: "/work")),
        ("python", ["-m"], .inline),
        ("python", ["-uWignore", "sync.py"], .file("/work/sync.py")),
        ("python", ["-uc", "print()", "sync.py"], .inline),
        ("shell", ["-lc", "bun sync.js", "sync.sh"], .inline),
        ("shell", ["-eo", "pipefail", "sync.sh"], .file("/work/sync.sh")),
        ("shell", ["+o", "sync.js", "sync.sh"], .file("/work/sync.sh")),
        ("shell", ["sync.sh", "-c"], .file("/work/sync.sh")),
        ("perl", ["-MData::Dumper", "-w", "sync.pl"], .file("/work/sync.pl")),
        ("perl", ["-ne", "print", "sync.pl"], .inline),
        ("perl", ["-lne", "sync.js", "sync.pl"], .inline),
        ("perl", ["-0777ne", "sync.js", "sync.pl"], .inline),
        ("perl", ["-0x41pe", "sync.js", "sync.pl"], .inline),
        ("perl", ["-l", "-0777", "-n", "sync.pl"], .file("/work/sync.pl")),
        ("perl", ["-de", "sync.js", "sync.pl"], .inline),
        ("ruby", ["-I", "lib", "-rjson", "sync.rb"], .file("/work/sync.rb")),
        ("ruby", ["-0777ne", "sync.js", "sync.rb"], .inline),
        ("ruby", ["-W0e", "sync.js", "sync.rb"], .inline),
        ("ruby", ["-Kue", "sync.js", "sync.rb"], .inline),
        ("ruby", ["-W0", "sync.rb"], .file("/work/sync.rb")),
    ])
    func aCommandLineNamesItsScript(_ host: String, _ arguments: [String], _ want: Script) throws {
        #expect(try read(host, arguments) == want)
    }

    @Test(arguments: [
        (.team(identifier: "bun", team: "7FRXF46ZSN"), "bun"), (.team(identifier: "org.python.python", team: "BMM5U3QVKW"), "python"),
        (.apple(identifier: "com.apple.python3"), "python"), (.apple(identifier: "com.apple.perl5"), "perl"), (.apple(identifier: "com.apple.zsh"), "shell"),
        (.team(identifier: "bun", team: "AAAAAAAAAA"), nil), (.team(identifier: "other", team: "7FRXF46ZSN"), nil), (.apple(identifier: "bun"), nil),
        (.team(identifier: "com.apple.zsh", team: "AAAAAAAAAA"), nil), (.adHoc(hash: Data(repeating: 1, count: 20)), nil),
    ] as [(Signer, String?)])
    func aHostIsKnownByItsSignerOnly(_ signer: Signer, _ name: String?) {
        #expect(ScriptHost(signer: signer)?.name == name)
    }

    @Test func everyKnownSignerCanBeCheckedAndNamesOneHost() {
        #expect(ScriptHost.signers.filter { !$0.checkable } == [])
        #expect(Set(ScriptHost.signers).count == ScriptHost.signers.count)
    }

    @Test func theKernelsBytesReadAsArgumentsAndStopBeforeTheEnvironment() {
        func bytes(_ count: Int32, _ text: String) -> [UInt8] { withUnsafeBytes(of: count) { Array($0) } + Array(text.utf8) }
        let read = ScriptHost.Launch(bytes: bytes(3, "/x/bun\0\0\0\0bun\0\0a b\0HOME=/me\0"))
        #expect(read?.path == "/x/bun")
        #expect(read?.arguments == ["bun", "", "a b"])
        #expect(ScriptHost.Launch(bytes: bytes(2, "/x/bun\0bun\0sync.js"))?.arguments == ["bun", "sync.js"])
        #expect(ScriptHost.Launch(bytes: bytes(0, "/x/bun\0"))?.arguments == [])
        #expect(ScriptHost.Launch(bytes: [1, 0]) == nil)
    }
}
