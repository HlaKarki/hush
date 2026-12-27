import Foundation
import Testing
import HushCore

@Suite struct ScriptArgumentsTests {
    // Every path but /work/gone.js is a file here, so a line reads as unnamed for its shape alone.
    private func read(_ line: String) -> Script {
        ScriptHost.script(arguments: line.split(separator: " ").map(String.init), agent: "/hush/agent.ts") { path in
            let path = URL(fileURLWithPath: path).standardizedFileURL.path
            return ["/link.ts", "/dev/fd/9"].contains(path) ? "/hush/agent.ts" : path == "/work/gone.js" ? nil : path
        }
    }

    @Test(arguments: [
        ("bun /hush/agent.ts", Script.agent),
        ("bun /hush/agent.ts --flag value", .agent),
        ("bun /link.ts", .agent),
        ("bun /abs/x.ts /hush/agent.ts", .file("/abs/x.ts")),
        ("node /abs/x.js ./other.js", .file("/abs/x.js")),
        ("deno /abs/x.ts", .file("/abs/x.ts")),
        ("python3 /abs/x.py", .file("/abs/x.py")),
        ("sh /abs/x.sh", .file("/abs/x.sh")),
        ("sh /abs/x.sh -c", .file("/abs/x.sh")),
    ])
    func aFileGivenFirstIsTheScript(_ line: String, _ want: Script) {
        #expect(read(line) == want)
    }

    @Test(arguments: [
        "bun --seed ./evil.js /hush/agent.ts", "bun -r ./evil.js /hush/agent.ts", "bun --preload=./evil.js /hush/agent.ts",
        "bun test /hush/agent.ts ./evil.test.js", "bun -u /hush/agent.ts ./evil.js", "bun run /hush/agent.ts", "bun -- /hush/agent.ts",
        "bun /work/gone.js /hush/agent.ts", "bun ./x.ts", "bun ../hush/agent.ts", "bun x.ts", "bun src/x.ts", "bun -", "bun",
        "node ./x.js /hush/agent.ts", "deno ./x.ts", "python3 ./x.py", "sh ./x.sh",
        "bash /dev/fd/63", "bun /dev/fd/9", "bun /dev/stdin /hush/agent.ts", "sh /work/../dev/fd/63",
        "node --snapshot-blob s.blob /hush/agent.ts", "node --build-snapshot-config snap.json /hush/agent.ts", "node --test ./a.js ./b.js",
        "node inspect /hush/agent.ts", "deno run -A /hush/agent.ts", "deno https://x.dev/a.ts",
        "perl -Ve CODE x.pl", "perl -lne CODE x.pl", "perl -w ./x.pl", "ruby -0777ne CODE x.rb", "uv run python x.py", "uv run ./x.py",
        "python3 -m x", "python3 -c CODE ./x.py", "python3 x.py", "sh -c CODE", "sh -e ./x.sh", "sh +x ./x.sh",
    ])
    func anyOtherLineNamesNoScript(_ line: String) {
        #expect(read(line) == .inline)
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
        let read = ScriptHost.Launch(bytes: bytes(3, "/x/bun\0\0bun\0\0a b\0HOME=/me\0"))
        #expect(read?.path == "/x/bun")
        #expect(read?.arguments == ["bun", "", "a b"])
        #expect(ScriptHost.Launch(bytes: bytes(2, "/x/node\0node\0sync.js"))?.arguments == ["node", "sync.js"])
        #expect(ScriptHost.Launch(bytes: bytes(0, "/x/bun\0\0"))?.arguments == [])
        #expect(ScriptHost.Launch(bytes: bytes(1, "/x/bun"))?.arguments == [])
        #expect(ScriptHost.Launch(bytes: [1, 0]) == nil)
    }

    @Test(arguments: ["/x/bun", "/x/node", "/x/node8", "/x/python", "/x/python3", "/x/python3.", "/x/python3.1", "/x/python3.14"])
    func anEmptyFirstArgumentKeepsItsPlace(_ path: String) {
        let padding = String(repeating: "\0", count: 8 - path.utf8.count % 8)
        let read = ScriptHost.Launch(bytes: bytes(3, path + padding + "\0/a.js\0/b.js\0HOME=/me\0"))
        #expect(read?.path == path)
        #expect(read?.arguments == ["", "/a.js", "/b.js"])
    }

    private func bytes(_ count: Int32, _ text: String) -> [UInt8] {
        withUnsafeBytes(of: count) { Array($0) } + Array(text.utf8)
    }
}
