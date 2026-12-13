import Foundation

// The extensions the user keeps in every Space. Spaces on one engine profile hold one copy of each extension, so each call
// takes the group of Spaces on a profile, and Hush installs a shared extension into a profile when it loads.
public struct ExtensionShares: Codable, Equatable, Sendable {
    public struct Shared: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        // The folder of an extension Hush loaded unpacked or its kept packed file, and nil for one from the Chrome Web Store.
        public var path: String?
        // The Spaces the user removed it from, which stay without it.
        public var except: [String]
        // Whether a Space made later on a new profile gets it.
        public var later: Bool

        public init(id: String, name: String, path: String?, except: [String] = [], later: Bool = true) {
            self.id = id
            self.name = name
            self.path = path
            self.except = except
            self.later = later
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            name = try values.decode(String.self, forKey: .name)
            path = try values.decodeIfPresent(String.self, forKey: .path)
            except = try values.decodeIfPresent([String].self, forKey: .except) ?? []
            later = try values.decodeIfPresent(Bool.self, forKey: .later) ?? true
        }
    }

    public var shared: [Shared]
    // The Spaces that still hold an extension the user took out of all of them, by extension id.
    public var removals: [String: [String]]
    // Whether the Extensions page shows Developer options.
    public var developer: Bool

    public init(shared: [Shared] = [], removals: [String: [String]] = [:], developer: Bool = false) {
        self.shared = shared
        self.removals = removals
        self.developer = developer
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        shared = try values.decodeIfPresent([Shared].self, forKey: .shared) ?? []
        removals = try values.decodeIfPresent([String: [String]].self, forKey: .removals) ?? [:]
        developer = try values.decodeIfPresent(Bool.self, forKey: .developer) ?? false
    }

    public func isShared(_ id: String) -> Bool { shared.contains { $0.id == id } }

    public mutating func share(_ id: String, name: String, path: String?) {
        shared.removeAll { $0.id == id }
        shared.append(Shared(id: id, name: name, path: path))
        removals[id] = nil
    }

    // The Spaces on the user's profile keep the extension, and a Space the user already removed it from has nothing to lose.
    public mutating func unshare(_ id: String, keep: [String], spaces: [String]) {
        guard let record = shared.first(where: { $0.id == id }) else { return }
        shared.removeAll { $0.id == id }
        let losing = spaces.filter { !keep.contains($0) && !record.except.contains($0) }
        removals[id] = losing.isEmpty ? nil : losing
    }

    // The engine removes the extension from the profile the user answered in, so its Spaces never wait for a removal.
    public mutating func removed(_ id: String, from group: [String], everywhere: Bool, spaces: [String]) {
        guard let index = shared.firstIndex(where: { $0.id == id }) else { return }
        if everywhere { return unshare(id, keep: group, spaces: spaces) }
        for space in group where !shared[index].except.contains(space) { shared[index].except.append(space) }
    }

    public mutating func added(_ id: String, in group: [String]) {
        if let index = shared.firstIndex(where: { $0.id == id }) { shared[index].except.removeAll { group.contains($0) } }
        for space in group { drop(space, fromRemovalsOf: id) }
    }

    // A Space made on another Space's profile shares what that profile holds, so it goes without what that Space went without.
    public mutating func joined(_ space: String, like other: String) {
        for index in shared.indices where shared[index].except.contains(other) && !shared[index].except.contains(space) {
            shared[index].except.append(space)
        }
        for id in Array(removals.keys) where removals[id]?.contains(other) == true && removals[id]?.contains(space) == false {
            removals[id]?.append(space)
        }
    }

    // A Space made on a new profile starts with none of the extensions, so it joins each one's exceptions unless the user wants it in later Spaces.
    public mutating func made(_ space: String) {
        for index in shared.indices where !shared[index].later && !shared[index].except.contains(space) { shared[index].except.append(space) }
    }

    // Every Space outside `keep` owes a removal, whether or not the extension was shared.
    public mutating func removeEverywhere(_ id: String, keep: [String], spaces: [String]) {
        shared.removeAll { $0.id == id }
        let losing = spaces.filter { !keep.contains($0) }
        removals[id] = losing.isEmpty ? nil : losing
    }

    // `lacking` are the Spaces that don't hold it now, so turning it on leaves them as they are and a Space made later takes it.
    public mutating func setLater(_ id: String, name: String, path: String?, on: Bool, lacking: [String]) {
        if let index = shared.firstIndex(where: { $0.id == id }) {
            shared[index].later = on
        } else if on {
            shared.append(Shared(id: id, name: name, path: path, except: lacking, later: true))
        }
    }

    // Some Space of the group still has a shared install owed.
    public func wants(_ id: String, in group: [String]) -> Bool {
        guard let record = shared.first(where: { $0.id == id }) else { return false }
        return !group.allSatisfy(record.except.contains)
    }

    public mutating func dropSpace(_ space: String) {
        for index in shared.indices { shared[index].except.removeAll { $0 == space } }
        for id in Array(removals.keys) { drop(space, fromRemovalsOf: id) }
    }

    fileprivate mutating func drop(_ space: String, fromRemovalsOf id: String) {
        guard let left = removals[id]?.filter({ $0 != space }) else { return }
        removals[id] = left.isEmpty ? nil : left
    }
}

public enum ExtensionStep: Equatable, Sendable {
    case install(id: String, path: String?)
    case uninstall(id: String)
}

public enum ExtensionPlan {
    // What one profile has to gain and lose for the Spaces on it, and the shares with their removals taken off the list.
    // The profile keeps a shared extension while any of its Spaces still wants it.
    public static func steps(_ shares: ExtensionShares, spaces group: [String], installed: Set<String>)
        -> (steps: [ExtensionStep], shares: ExtensionShares) {
        var after = shares
        var steps: [ExtensionStep] = []
        for id in shares.removals.keys.sorted() where shares.removals[id]?.contains(where: group.contains) == true {
            if installed.contains(id) { steps.append(.uninstall(id: id)) }
            for space in group { after.drop(space, fromRemovalsOf: id) }
        }
        for record in shares.shared where !group.allSatisfy(record.except.contains) && !installed.contains(record.id) {
            steps.append(.install(id: record.id, path: record.path))
        }
        return (steps, after)
    }
}
