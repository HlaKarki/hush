import Foundation

// What a script host runs. The host itself, like bun or zsh, says nothing about who connects.
public enum Script: Equatable, Hashable, Sendable {
    case agent
    case file(String)
    case module(String, folder: String)
    case inline

    public var name: String? {
        switch self {
        case .agent, .inline: nil
        case .file(let path): ProgramName.clean((path as NSString).lastPathComponent)
        case .module(let name, _): ProgramName.clean(name)
        }
    }

    public var folder: String? {
        switch self {
        case .agent, .inline: nil
        case .file(let path): (path as NSString).deletingLastPathComponent
        case .module(_, let folder): folder
        }
    }
}

// A program that runs other people's code, with the flags of its command line that hide where the script is.
public struct ScriptHost: Equatable, Sendable {
    public let name: String
    // Flags whose value is the next argument.
    public let valueFlags: Set<String>
    public let inlineFlags: Set<String>
    // Letters that take the rest of their own argument as a value, like perl's -MData::Dumper.
    public let attachedLetters: Set<Character>
    let inlineWords: Set<String>
    let moduleFlag: String?

    init(_ name: String, values: Set<String> = [], inline: Set<String> = [], attached: String = "", inlineWords: Set<String> = [], module: String? = nil) {
        self.name = name
        valueFlags = values
        inlineFlags = inline
        attachedLetters = Set(attached)
        self.inlineWords = inlineWords
        moduleFlag = module
    }

    public static let all: [ScriptHost] = [
        ScriptHost("bun", values: ["-r", "--preload", "--require", "--import", "--cwd", "--env-file", "--port", "--tsconfig-override"],
                   inline: ["-e", "--eval", "-p", "--print"]),
        ScriptHost("node", values: ["-r", "--require", "--import", "--loader", "--experimental-loader", "--env-file", "-C", "--conditions"],
                   inline: ["-e", "--eval", "-p", "--print"]),
        ScriptHost("deno", values: ["-c", "--config", "--import-map"], inlineWords: ["eval"]),
        ScriptHost("python", values: ["-W", "-X"], inline: ["-c"], module: "-m"),
        ScriptHost("ruby", values: ["-C", "-E", "-I", "-r"], inline: ["-e"], attached: "0FKTWix"),
        ScriptHost("perl", values: ["-I"], inline: ["-e", "-E"], attached: "0CDFMVdilmx"),
        ScriptHost("uv"),
        ScriptHost("shell", values: ["-o", "+o", "--rcfile", "--init-file"], inline: ["-c", "-s"]),
    ]

    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish"]

    // python3.12 and perl5.34 carry their version in the file name.
    public init?(file path: String) {
        var file = (path as NSString).lastPathComponent.lowercased()
        while let last = file.last, last.isNumber || last == "." || last == "-" { file.removeLast() }
        let name = Self.shells.contains(file) ? "shell" : file
        guard let host = Self.all.first(where: { $0.name == name }) else { return nil }
        self = host
    }

    // Code with no file asks the user in every session, so a flag missing from the lists is skipped and never counts as inline.
    public func script(arguments: [String], folder: String, agent: String, resolve: (String) -> String?) -> Script {
        var rest = arguments.dropFirst()
        var flags = true
        while let argument = rest.popFirst() {
            if flags, argument == "--" { flags = false; continue }
            if flags, argument == "-" { return .inline }
            if flags, argument.count > 1, argument.hasPrefix("-") || (argument.hasPrefix("+") && valueFlags.contains("+o")) {
                switch kind(of: argument) {
                case .plain: break
                case .value: rest = rest.dropFirst()
                case .inline: return .inline
                case .module(let attached):
                    guard let name = attached ?? rest.first else { return .inline }
                    return .module(name, folder: folder)
                }
                continue
            }
            if inlineWords.contains(argument) { return .inline }
            let path = argument.hasPrefix("/") ? argument : folder + "/" + argument
            if let file = resolve(path) { return file == agent ? .agent : .file(file) }
        }
        return .inline
    }

    private enum Kind { case plain, value, inline, module(attached: String?) }

    private func kind(of argument: String) -> Kind {
        if valueFlags.contains(argument) { return .value }
        if argument.hasPrefix("--") {
            return inlineFlags.contains(String(argument.prefix { $0 != "=" })) ? .inline : .plain
        }
        var letters = argument.dropFirst()
        while let letter = letters.popFirst() {
            let flag = "\(argument.first!)\(letter)"
            if inlineFlags.contains(flag) { return .inline }
            if flag == moduleFlag { return .module(attached: letters.isEmpty ? nil : String(letters)) }
            if attachedLetters.contains(letter) { return .plain }
            if valueFlags.contains(flag) { return letters.isEmpty ? .value : .plain }
        }
        return .plain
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
