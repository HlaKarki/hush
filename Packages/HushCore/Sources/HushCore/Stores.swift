import Foundation

// One login identity. The user edits spaces.json by hand, so every field but id and name is optional on disk.
public struct Space: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    // The engine's folder for the profile, set once Hush has made it.
    public var profile: String?
    public var color: String?
    // One emoji or letter shown in the Space bar instead of the color dot.
    public var icon: String?
    public var sites: [String]

    public init(id: String, name: String, profile: String? = nil, color: String? = nil, sites: [String] = []) {
        self.id = id
        self.name = name
        self.profile = profile
        self.color = color
        self.sites = sites
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        profile = try c.decodeIfPresent(String.self, forKey: .profile)
        color = try c.decodeIfPresent(String.self, forKey: .color)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        sites = try c.decodeIfPresent([String].self, forKey: .sites) ?? []
    }
}

// What belongs to a profile rather than to one of the Spaces on it.
public struct ProfileState: Codable, Equatable, Sendable {
    // The SiteSearch.seedVersion the profile last got, so a starter the user removes stays removed.
    public var searchSeed: Int?
    // The last visit id copied from each Arc profile's History, so a second Arc import copies only newer visits.
    public var arcHistory: [String: Int64]?
    // Nothing reads these marks, which an import from the earlier Chromium build left, but a save without them would drop them from the user's file.
    public var hushHistory: [String: Int64]?

    public init(searchSeed: Int? = nil, arcHistory: [String: Int64]? = nil, hushHistory: [String: Int64]? = nil) {
        self.searchSeed = searchSeed
        self.arcHistory = arcHistory
        self.hushHistory = hushHistory
    }
}

public enum SpaceNameProblem: Error, Equatable, Sendable {
    case empty
    case taken(String)
}

public enum SpaceStore {
    public static let defaults = [
        Space(id: "general", name: "General"),
        Space(id: "campus", name: "Campus"),
        Space(id: "office", name: "Office"),
        Space(id: "personal", name: "Personal"),
    ]

    private struct File: Codable {
        var version = 2
        var spaces: [Space]
        // Keyed by profile folder, since several Spaces can share one profile.
        var profiles: [String: ProfileState]?
    }

    // Version 1 kept a profile's marks on its one Space.
    private struct Version1: Decodable {
        struct Entry: Decodable {
            var profile: String?
            var searchSeed: Int?
            var arcHistory: [String: Int64]?
        }
        var spaces: [Entry]
    }

    // A file the user broke by hand must not cost Hush its Spaces, so a bad file gives the defaults plus the reason.
    public static func load(from url: URL) -> (spaces: [Space], profiles: [String: ProfileState], problem: String?) {
        guard let data = try? Data(contentsOf: url) else { return (defaults, [:], nil) }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else {
            return (defaults, [:], "\(url.lastPathComponent) isn't valid, so Hush is using the default Spaces")
        }
        let ids = file.spaces.map(\.id)
        if let twice = ids.first(where: { id in ids.filter { $0 == id }.count > 1 }) {
            return (defaults, [:], "\(url.lastPathComponent) has two Spaces with the id \(twice), so Hush is using the default Spaces")
        }
        if file.spaces.isEmpty { return (defaults, [:], "\(url.lastPathComponent) has no Spaces, so Hush is using the default ones") }
        guard file.version < 2 else { return (file.spaces, file.profiles ?? [:], nil) }
        var profiles: [String: ProfileState] = [:]
        for entry in (try? JSONDecoder().decode(Version1.self, from: data))?.spaces ?? [] {
            guard let folder = entry.profile, entry.searchSeed != nil || entry.arcHistory != nil else { continue }
            profiles[folder] = ProfileState(searchSeed: entry.searchSeed, arcHistory: entry.arcHistory)
        }
        return (file.spaces, profiles, nil)
    }

    public static func save(_ spaces: [Space], profiles: [String: ProfileState], to url: URL) throws {
        try JSONFile.write(File(spaces: spaces, profiles: profiles), to: url)
    }

    // The other Spaces on this Space's profile, which share its cookies, extensions and history. A Space whose profile
    // was never made shares with nobody.
    public static func sharing(_ id: String, in spaces: [Space]) -> [Space] {
        guard let folder = spaces.first(where: { $0.id == id })?.profile else { return [] }
        return spaces.filter { $0.id != id && $0.profile == folder }
    }

    public static func find(_ query: String, in spaces: [Space]) -> Space? {
        let wanted = query.lowercased()
        return spaces.first { $0.id == wanted || $0.name.lowercased() == wanted }
    }

    // Ctrl+1 to Ctrl+9 pick a Space, so a tenth would have no shortcut.
    public static let limit = 9

    public static func renamed(_ spaces: [Space], id: String, to text: String) -> Result<[Space], SpaceNameProblem> {
        guard let index = spaces.firstIndex(where: { $0.id == id }) else { return .success(spaces) }
        return checked(text, in: spaces.filter { $0.id != id }).map { name in
            var renamed = spaces
            renamed[index].name = name
            return renamed
        }
    }

    // The app treats the first Space as General, so it never moves and nothing lands before it.
    public static func moved(_ spaces: [Space], id: String, to index: Int) -> [Space] {
        guard let from = spaces.firstIndex(where: { $0.id == id }), from > 0 else { return spaces }
        var moved = spaces
        let space = moved.remove(at: from)
        moved.insert(space, at: min(max(index, 1), moved.count))
        return moved
    }

    // profile names the folder of the Space it was made from, and nil gets a profile of its own at the first load.
    public static func added(_ spaces: [Space], name text: String, color: String, profile: String? = nil) -> Result<[Space], SpaceNameProblem> {
        checked(text, in: spaces).map { name in
            let words = name.lowercased().split { !("a"..."z").contains($0) && !("0"..."9").contains($0) }
            let slug = String(words.joined(separator: "-").prefix(32)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            let base = slug.isEmpty ? "space" : slug
            let taken = Set(spaces.flatMap { [$0.id, $0.name.lowercased()] })
            let id = taken.contains(base) ? (2...).lazy.map { "\(base)-\($0)" }.first { !taken.contains($0) }! : base
            return spaces + [Space(id: id, name: name, profile: profile, color: color)]
        }
    }

    // find matches a name or an id, so a name another Space answers to would leave agents picking the wrong Space.
    private static func checked(_ text: String, in others: [Space]) -> Result<String, SpaceNameProblem> {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failure(.empty) }
        let wanted = name.lowercased()
        if let other = others.first(where: { $0.id == wanted || $0.name.lowercased() == wanted }) { return .failure(.taken(other.name)) }
        return .success(name)
    }
}

public struct TaskRecord: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case running, suspended, ended }

    public var name: String
    public var space: String
    public var allow: [String]
    public var state: State
    public var pages: [String]
    public var created: Date
    // Tells an agent that calls for the task again why it's gone.
    public var closedByUser: Bool?

    public init(name: String, space: String, allow: [String], state: State, pages: [String], created: Date) {
        self.name = name
        self.space = space
        self.allow = allow
        self.state = state
        self.pages = pages
        self.created = created
    }
}

// Each task owns tasks/<name>/ with task.json and log.jsonl.
public enum TaskStore {
    // Names become folder names, so only short slugs get through.
    public static func nameProblem(_ name: String) -> String? {
        let ok = name.range(of: "^[a-z0-9][a-z0-9_-]{0,63}$", options: .regularExpression) != nil
        return ok ? nil : "a task name is 1 to 64 lowercase letters, digits, - or _, starting with a letter or digit"
    }

    private nonisolated(unsafe) static let stamp = ISO8601DateFormatter()

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func read(_ name: String, root: URL) throws -> TaskRecord? {
        let file = root.appending(path: "\(name)/task.json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(TaskRecord.self, from: data)
    }

    public static func write(_ record: TaskRecord, root: URL) throws {
        let dir = root.appending(path: record.name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try encoder().encode(record).write(to: dir.appending(path: "task.json"), options: .atomic)
    }

    public static func appendLog(_ entry: [String: JSON], task: String, root: URL) throws {
        try append(entry, to: root.appending(path: "\(task)/log.jsonl"))
    }

    // Reads of the user's tabs and history belong to no task, so they share one file beside the task folders.
    public static func appendRead(_ entry: [String: JSON], root: URL) throws {
        try append(entry, to: root.appending(path: "reads.jsonl"))
    }

    public static func appendEdit(_ entry: [String: JSON], root: URL) throws {
        try append(entry, to: root.appending(path: "edits.jsonl"))
    }

    private static func append(_ entry: [String: JSON], to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var line = entry
        line["at"] = .string(stamp.string(from: Date()))
        let data = try encoder().encode(JSON.object(line)) + Data("\n".utf8)
        guard let handle = try? FileHandle(forWritingTo: file) else { return try data.write(to: file) }
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    public static func all(root: URL) -> [TaskRecord] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().compactMap { try? read($0, root: root) }
    }
}
