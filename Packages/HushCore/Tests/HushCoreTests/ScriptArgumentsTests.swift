import Foundation
import Testing
import HushCore

@Suite struct ScriptArgumentsTests {
    private static let files: Set<String> = [
        "/work/sync.js", "/work/sync.py", "/work/sync.rb", "/work/sync.pl", "/work/sync.sh", "/work/test/boot.test.ts",
        "/work/setup.ts", "/work/.env", "/work/data.json", "/work/-odd.js", "/hush/agent/src/main.ts",
    ]

    private func read(_ host: String, _ arguments: [String]) throws -> Script {
        let host = try #require(ScriptHost(file: "/usr/local/bin/\(host)"))
        return host.script(arguments: [host.name] + arguments, folder: "/work", agent: "/hush/agent/src/main.ts") { path in
            let path = URL(fileURLWithPath: path).standardizedFileURL.path
            return path == "/link/main.ts" ? "/hush/agent/src/main.ts" : Self.files.contains(path) ? path : nil
        }
    }

    @Test(arguments: ScriptHost.all)
    func eachListedFlagReadsAsItsKind(_ host: ScriptHost) throws {
        for flag in host.valueFlags {
            #expect(try read(host.name, [flag, "/work/setup.ts", "sync.js"]) == .file("/work/sync.js"), "\(host.name) \(flag)")
        }
        for flag in host.inlineFlags {
            #expect(try read(host.name, [flag, "sync.js"]) == .inline, "\(host.name) \(flag)")
        }
        for letter in host.attachedLetters {
            // Every letter of the rest belongs to the value, so an e or a c in it starts no inline code.
            #expect(try read(host.name, ["-\(letter)ec", "sync.js"]) == .file("/work/sync.js"), "\(host.name) -\(letter)")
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
        ("node", ["-pe", "1", "sync.js"], .inline),
        ("node", ["--env-file", ".env", "sync.js"], .file("/work/sync.js")),
        ("deno", ["run", "-A", "sync.js"], .file("/work/sync.js")),
        ("deno", ["eval", "sync.js"], .inline),
        ("python3.12", ["-um", "http.server", "sync.py"], .module("http.server", folder: "/work")),
        ("python", ["-mhttp.server"], .module("http.server", folder: "/work")),
        ("python", ["-m"], .inline),
        ("python", ["-uWignore", "sync.py"], .file("/work/sync.py")),
        ("python", ["-uc", "print()", "sync.py"], .inline),
        ("zsh", ["-lc", "bun sync.js", "sync.sh"], .inline),
        ("bash", ["-eo", "pipefail", "sync.sh"], .file("/work/sync.sh")),
        ("bash", ["+o", "sync.js", "sync.sh"], .file("/work/sync.sh")),
        ("bash", ["sync.sh", "-c"], .file("/work/sync.sh")),
        ("perl", ["-MData::Dumper", "-w", "sync.pl"], .file("/work/sync.pl")),
        ("perl", ["-ne", "print", "sync.pl"], .inline),
        ("ruby", ["-I", "lib", "-rjson", "sync.rb"], .file("/work/sync.rb")),
    ])
    func aCommandLineNamesItsScript(_ host: String, _ arguments: [String], _ want: Script) throws {
        #expect(try read(host, arguments) == want)
    }

    @Test(arguments: [
        ("/opt/homebrew/Python.app/Contents/MacOS/Python", "python"), ("/usr/bin/perl5.34", "perl"), ("/bin/zsh", "shell"),
        ("/x/uv", "uv"), ("/x/claude", nil), ("/x/bundle", nil), ("/x/2.1.354", nil),
    ])
    func aHostIsKnownByItsFileName(_ path: String, _ name: String?) {
        #expect(ScriptHost(file: path)?.name == name)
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
