import Foundation

// Who signed a program, in the terms the signer check takes for a running process.
public enum Signer: Hashable, Sendable {
    case team(identifier: String, team: String)
    case apple(identifier: String)
    case adHoc(hash: Data)

    // The signer check crashes the app on a very long name or a NUL, so a signer it can't take never reaches it.
    public var checkable: Bool {
        func fits(_ text: String) -> Bool { (1...255).contains(text.utf8.count) && !text.utf8.contains(0) }
        return switch self {
        case .team(let identifier, let team): fits(identifier) && fits(team)
        case .apple(let identifier): fits(identifier)
        case .adHoc(let hash): hash.count == 20
        }
    }

    public var identifier: String? {
        switch self {
        case .team(let identifier, _), .apple(let identifier): identifier
        case .adHoc: nil
        }
    }
}

public enum Driver: Hashable, Sendable {
    case program(Signer)
    // With no app above it, the outermost script stands in for one.
    case script(Script, host: Signer)
}

// macOS reuses process ids, so a process is its id with its start time.
public struct ProcessStamp: Hashable, Sendable {
    public let pid: Int32
    public let started: UInt64

    public init(pid: Int32, started: UInt64) {
        self.pid = pid
        self.started = started
    }
}

public struct Hop: Sendable {
    public enum Role: Sendable {
        case host(Script, signer: Signer)
        case tool
        // A nil signer means the running process didn't match what its file says.
        case program(signer: Signer?, name: String, maker: String?)
        case closed(name: String)
        // Above the driver only the process itself matters.
        case unread
    }

    public let process: ProcessStamp
    public let role: Role

    public init(process: ProcessStamp, role: Role) {
        self.process = process
        self.role = role
    }
}

public enum ProgramName {
    // A program picks its own name, so line breaks and characters that reorder text go before the user reads it.
    public static func clean(_ text: String) -> String {
        let kept = OneLine.join(text).unicodeScalars.filter { ![.control, .format].contains($0.properties.generalCategory) }
        return String(String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces).prefix(60))
    }

    static func title(_ name: String?, driver: Driver?, script: Script?) -> String {
        if case .script(let own, _)? = driver, own == script { return name ?? "" }
        if script == .inline { return name.map { "Code run by \($0)" } ?? "Code with no file" }
        guard let file = script?.name else { return name ?? "" }
        return "\(file), run by \(name ?? "")"
    }
}

// Who holds one connection: the nearest real program above it, and the script that connected.
public struct Caller: Equatable, Sendable {
    public let driver: Driver?
    public let script: Script?
    public let host: Signer?
    public let name: String?
    public let maker: String?
    public let processes: [ProcessStamp]

    public var storable: Bool { driver != nil && script != .inline }
    public var title: String { ProgramName.title(name, driver: driver, script: script) }

    // The chain runs from the process that connected up through its parents.
    public init?(chain: [Hop]) {
        guard let peer = chain.first else { return nil }
        var read: [ProcessStamp] = []
        var outermost: (script: Script, signer: Signer)?
        var above: (signer: Signer?, name: String, maker: String?)?
        walk: for hop in chain {
            switch hop.role {
            case .closed: break walk
            case .host(let script, let signer) where above == nil && script != .inline: outermost = (script, signer)
            case .program(let signer, let name, let maker) where above == nil: above = (signer, name, maker)
            default: break
            }
            read.append(hop.process)
        }
        processes = read
        maker = above?.maker.map(ProgramName.clean)
        switch peer.role {
        case .host(let own, let signer): (script, host) = (own, signer)
        case .tool: (script, host) = (.inline, nil)
        case .program, .closed, .unread: (script, host) = (nil, nil)
        }
        if let above {
            driver = above.signer.map(Driver.program)
            name = ProgramName.clean(above.name)
        } else if case .closed(let file) = peer.role {
            driver = nil
            name = ProgramName.clean(file)
        } else {
            driver = outermost.map { .script($0.script, host: $0.signer) }
            name = outermost.map { $0.script.name ?? "Hush's agent" }
        }
    }
}

// programs.json: each program that asked to drive Hush, with the user's answer.
public struct ProgramBook: Codable, Equatable, Sendable {
    public struct Program: Codable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let maker: String?
        public let driver: Driver
        public let script: Script?
        public let host: Signer?
        public var allowed: Bool

        func fits(_ caller: Caller) -> Bool { driver == caller.driver && script == caller.script && host == caller.host }
    }

    static let current = 1
    private var version = ProgramBook.current
    public private(set) var programs: [Program] = []

    public init() {}

    // No file reads as nil. A file that is there and can't be read throws, so nobody writes a new list over the user's answers.
    public static func read(from file: URL) throws -> ProgramBook? {
        let data: Data
        do { data = try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return nil }
        return try JSONDecoder().decode(ProgramBook.self, from: data)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        guard version == Self.current else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: values, debugDescription: "version \(version) is not \(Self.current)")
        }
        programs = try values.decode([Program].self, forKey: .programs)
    }

    public func answer(for caller: Caller) -> Program? {
        programs.first { $0.fits(caller) }
    }

    public mutating func record(_ caller: Caller, allowed: Bool) {
        guard caller.storable, let driver = caller.driver else { return }
        if let index = programs.firstIndex(where: { $0.fits(caller) }) {
            programs[index].allowed = allowed
            return
        }
        let last = programs.compactMap { Int($0.id.dropFirst()) }.max() ?? 0
        programs.append(Program(id: "p\(last + 1)", name: caller.name ?? "", maker: caller.maker, driver: driver, script: caller.script, host: caller.host, allowed: allowed))
    }

    // Rows that would read the same each say more, until every row differs.
    public func rowNames(home: String) -> [String: String] {
        var rows = programs.map { ProgramName.title($0.name, driver: $0.driver, script: $0.script) + ($0.script == nil ? ", directly" : "") }
        let details: [(Program) -> String?] = [
            { if case .script = $0.driver, $0.script == .agent { "through Hush's agent" } else { nil } },
            { program in
                var folder = program.script?.folder
                if folder == nil, case .script(let own, _) = program.driver { folder = own.folder }
                return folder.map { "in " + ($0 == home || $0.hasPrefix(home + "/") ? "~" + $0.dropFirst(home.count) : $0) }
            },
            { $0.host.flatMap(ScriptHost.init(signer:)).map { "with \($0.name)" } },
            { $0.maker.map { "made by \($0)" } },
        ]
        for detail in details {
            let counts = Dictionary(rows.map { ($0, 1) }, uniquingKeysWith: +)
            for (index, program) in programs.enumerated() where counts[rows[index]]! > 1 {
                if let more = detail(program) { rows[index] += ", \(more)" }
            }
        }
        var taken = Set<String>()
        for index in rows.indices {
            let row = rows[index]
            var number = 2
            while !taken.insert(rows[index]).inserted {
                rows[index] = "\(row), \(number)"
                number += 1
            }
        }
        return Dictionary(zip(programs.map(\.id), rows)) { first, _ in first }
    }
}

extension Script: Codable {
    private enum Keys: String, CodingKey { case agent, file, module, folder }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        if try values.decodeIfPresent(Bool.self, forKey: .agent) == true {
            self = .agent
        } else if let module = try values.decodeIfPresent(String.self, forKey: .module) {
            self = .module(module, folder: try values.decode(String.self, forKey: .folder))
        } else {
            self = .file(try values.decode(String.self, forKey: .file))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Keys.self)
        switch self {
        case .agent: try values.encode(true, forKey: .agent)
        case .file(let path): try values.encode(path, forKey: .file)
        case .module(let name, let folder):
            try values.encode(name, forKey: .module)
            try values.encode(folder, forKey: .folder)
        case .inline:
            throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath, debugDescription: "code with no file is never stored"))
        }
    }
}

extension Signer: Codable {
    private enum Keys: String, CodingKey { case identifier, team, apple, hash }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        if let hash = try values.decodeIfPresent(String.self, forKey: .hash) {
            self = .adHoc(hash: Data(hex: hash) ?? Data())
        } else if try values.decodeIfPresent(Bool.self, forKey: .apple) == true {
            self = .apple(identifier: try values.decode(String.self, forKey: .identifier))
        } else {
            self = .team(identifier: try values.decode(String.self, forKey: .identifier), team: try values.decode(String.self, forKey: .team))
        }
        guard checkable else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "a signer macOS can't check"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Keys.self)
        switch self {
        case .adHoc(let hash): try values.encode(hash.map { String(format: "%02x", $0) }.joined(), forKey: .hash)
        case .apple(let identifier):
            try values.encode(identifier, forKey: .identifier)
            try values.encode(true, forKey: .apple)
        case .team(let identifier, let team):
            try values.encode(identifier, forKey: .identifier)
            try values.encode(team, forKey: .team)
        }
    }
}

extension Driver: Codable {
    private enum Keys: String, CodingKey { case script, host }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        if let script = try values.decodeIfPresent(Script.self, forKey: .script) {
            self = .script(script, host: try values.decode(Signer.self, forKey: .host))
        } else {
            self = .program(try Signer(from: decoder))
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .script(let script, let host):
            var values = encoder.container(keyedBy: Keys.self)
            try values.encode(script, forKey: .script)
            try values.encode(host, forKey: .host)
        case .program(let signer): try signer.encode(to: encoder)
        }
    }
}

private extension Data {
    init?(hex: String) {
        let digits = Array(hex.utf8)
        guard digits.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        for at in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(decoding: digits[at..<at + 2], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(byte)
        }
        self = Data(bytes)
    }
}
