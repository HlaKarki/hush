import Foundation

// What a script host runs. The host itself, like bun or zsh, says nothing about who connects.
public enum Script: Equatable, Hashable, Sendable {
    case agent
    case file(String)
    case inline

    public var name: String? { file.map { ProgramName.clean($0.lastPathComponent) } }
    public var folder: String? { file?.deletingLastPathComponent }

    private var file: NSString? {
        if case .file(let path) = self { path as NSString } else { nil }
    }
}

// A program that runs other people's code.
public struct ScriptHost: Equatable, Sendable {
    public let name: String
    let signers: [Signer]

    // Anyone can sign ad hoc, so an interpreter built that way, like Homebrew's node, is a program of its own.
    public static let all: [ScriptHost] = [
        ScriptHost(name: "bun", signers: [.team(identifier: "bun", team: "7FRXF46ZSN")]),
        ScriptHost(name: "node", signers: [.team(identifier: "node", team: "HX7739G8FX")]),
        ScriptHost(name: "deno", signers: [.team(identifier: "deno", team: "2H4KBF436B")]),
        ScriptHost(name: "python", signers: [
            .team(identifier: "python3", team: "BMM5U3QVKW"), .team(identifier: "org.python.python", team: "BMM5U3QVKW"),
            .apple(identifier: "com.apple.python3"),
        ]),
        ScriptHost(name: "ruby", signers: [.apple(identifier: "com.apple.ruby")]),
        ScriptHost(name: "perl", signers: [.apple(identifier: "com.apple.perl"), .apple(identifier: "com.apple.perl5")]),
        ScriptHost(name: "uv", signers: [.team(identifier: "sh.astral.uv", team: "2DC432GLL2"), .team(identifier: "sh.astral.uvx", team: "2DC432GLL2")]),
        ScriptHost(name: "shell", signers: ["sh", "bash", "zsh", "dash", "ksh", "csh"].map { .apple(identifier: "com.apple.\($0)") }),
    ]

    public static let signers = all.flatMap(\.signers)

    public init?(signer: Signer) {
        guard let host = Self.all.first(where: { $0.signers.contains(signer) }) else { return nil }
        self = host
    }

    private init(name: String, signers: [Signer]) {
        self.name = name
        self.signers = signers
    }

    // An option can hide or replace the script and a bare word can be a command, so only a path given first names it.
    public static func script(arguments: [String], folder: String, agent: String, resolve: (String) -> String?) -> Script {
        guard arguments.count > 1, arguments[1].hasPrefix("/") || arguments[1].hasPrefix("./"),
              let file = resolve(arguments[1].hasPrefix("/") ? arguments[1] : folder + "/" + arguments[1]) else { return .inline }
        return file == agent ? .agent : .file(file)
    }

    public struct Launch: Equatable, Sendable {
        public let path: String
        public let arguments: [String]

        // The kernel's KERN_PROCARGS2 bytes: a count, the program's path, padding, the arguments, then the environment.
        public init?(bytes: [UInt8]) {
            let head = MemoryLayout<Int32>.size
            guard bytes.count > head else { return nil }
            let count = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
            var at = bytes[head...].firstIndex(of: 0) ?? bytes.count
            path = String(decoding: bytes[head..<at], as: UTF8.self)
            while at < bytes.count, bytes[at] == 0 { at += 1 }
            var found: [String] = []
            while found.count < count, at < bytes.count {
                let end = bytes[at...].firstIndex(of: 0) ?? bytes.count
                found.append(String(decoding: bytes[at..<end], as: UTF8.self))
                at = end + 1
            }
            arguments = found
        }
    }
}
