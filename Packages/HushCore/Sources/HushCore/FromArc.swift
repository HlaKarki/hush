import Foundation

// The Import from Arc pieces.
public enum FromArc {
    public enum Problem: Error, Equatable, Sendable {
        case unreadable
    }

    // What the import leaves in Arc. A note's text isn't in Arc's files on the Mac, so Hush can only count the notes.
    public struct Staying: Equatable, Sendable {
        public var notes = 0
        public var easels = 0
        public var otherTabs = 0

        public init(notes: Int = 0, easels: Int = 0, otherTabs: Int = 0) {
            self.notes = notes
            self.easels = easels
            self.otherTabs = otherTabs
        }

        public var line: String? {
            let parts = [(notes, "note", "notes"), (easels, "easel", "easels"),
                         (otherTabs, "tab that isn't a web page", "tabs that aren't web pages")]
                .filter { $0.0 > 0 }.map { "\($0.0) \($0.0 == 1 ? $0.1 : $0.2)" }
            return parts.isEmpty ? nil : "Staying in Arc: \(Prose.and(parts))"
        }
    }

    // Arc's StorableSidebar.json read for an import: each Space's pinned tabs and folders, and the favorites of each Arc profile.
    public struct Sidebar: Equatable, Sendable {
        public struct Space: Equatable, Sendable {
            public var name: String
            // The profile's folder in Arc's User Data: "Default", or the custom profile's folder.
            public var profile: String
            public var items: [PinnedItem]
        }

        public var spaces: [Space]
        public var favorites: [String: [Tab]]
        public var staying = Staying()

        // Arc writes each list as an id then its record, and only the records matter here.
        public static func parse(_ data: Data) throws -> Sidebar {
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let containers = (root["sidebar"] as? [String: Any])?["containers"] as? [[String: Any]],
                  let main = containers.first(where: { $0["spaces"] != nil }),
                  let rawSpaces = main["spaces"] as? [Any], let rawItems = main["items"] as? [Any] else {
                throw Problem.unreadable
            }
            var records: [String: [String: Any]] = [:]
            for case let record as [String: Any] in rawItems {
                if let id = record["id"] as? String { records[id] = record }
            }
            var reader = Reader(records: records)
            var spaces: [Space] = []
            for case let record as [String: Any] in rawSpaces {
                let ids = record["containerIDs"] as? [Any] ?? []
                guard let at = ids.firstIndex(where: { $0 as? String == "pinned" }), at + 1 < ids.count, let pinned = ids[at + 1] as? String else { continue }
                let title = (record["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                spaces.append(Space(name: title.isEmpty ? "Arc" : title, profile: profileKey(record["profile"]),
                                    items: reader.children(of: pinned)))
            }
            var favorites: [String: [Tab]] = [:]
            let top = main["topAppsContainerIDs"] as? [Any] ?? []
            for index in stride(from: 0, to: top.count - 1, by: 2) {
                guard let container = top[index + 1] as? String else { continue }
                favorites[profileKey(top[index]), default: []] += flatten(reader.children(of: container))
            }
            return Sidebar(spaces: spaces, favorites: favorites, staying: reader.staying)
        }

        private static func profileKey(_ value: Any?) -> String {
            guard let custom = (value as? [String: Any])?["custom"] as? [String: Any] else { return "Default" }
            return ((custom["_0"] as? [String: Any])?["directoryBasename"] as? String) ?? "custom"
        }

        private static func flatten(_ items: [PinnedItem]) -> [Tab] {
            items.flatMap { item -> [Tab] in
                switch item {
                case .tab(let tab): [tab]
                case .folder(let folder): flatten(folder.items)
                }
            }
        }

        private struct Reader {
            let records: [String: [String: Any]]
            // A file the user's sync mangled could loop a folder into itself, so each record reads once.
            var seen = Set<String>()
            var staying = Staying()

            mutating func children(of id: String) -> [PinnedItem] {
                guard seen.insert(id).inserted, let record = records[id] else { return [] }
                return (record["childrenIds"] as? [String] ?? []).flatMap { item($0) }
            }

            private mutating func item(_ id: String) -> [PinnedItem] {
                guard let record = records[id], let data = record["data"] as? [String: Any] else { return [] }
                let title = (record["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if let saved = data["tab"] as? [String: Any] {
                    guard seen.insert(id).inserted, let url = saved["savedURL"] as? String else { return [] }
                    guard let scheme = URL(string: url)?.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                        staying.otherTabs += 1
                        return []
                    }
                    var tab = Tab(url: url, title: saved["savedTitle"] as? String ?? "")
                    if !title.isEmpty, title != tab.title { tab.name = title }
                    return [.tab(tab)]
                }
                if data["list"] != nil {
                    return [.folder(PinnedFolder(name: title.isEmpty ? "Folder" : title, collapsed: true, items: children(of: id)))]
                }
                // A split shows as its tabs side by side, and Hush keeps them as plain pinned tabs in its place.
                if data["splitView"] != nil { return children(of: id) }
                guard seen.insert(id).inserted else { return [] }
                if data["arcDocument"] != nil { staying.notes += 1 }
                if data["easel"] != nil { staying.easels += 1 }
                return []
            }
        }

        // An Arc Space goes into the Hush Space with its name, else a new one while Hush has room. Each Arc profile's
        // favorites go with the first Arc Space on that profile, since Hush keeps favorites per Space. Its history goes
        // with the first step on that profile, so one Space gets each profile's history once. A new Space shares the
        // profile of the first Hush Space its Arc profile goes into, so the Arc profile's sign-ins stay in one place.
        public func plan(into hush: [HushCore.Space]) -> Plan {
            var steps: [Plan.Step] = []
            var leftOut: [String] = []
            var made: [String] = []
            var owners: [String: Int] = [:]
            var historyTaken = Set<String>()
            for (index, space) in spaces.enumerated() where owners[space.profile] == nil { owners[space.profile] = index }
            for (index, space) in spaces.enumerated() {
                let favorites = owners[space.profile] == index ? self.favorites[space.profile] ?? [] : []
                let count = Self.flatten(space.items).count + favorites.count
                guard count > 0 else { continue }
                let target: Plan.Target
                if let existing = SpaceStore.find(space.name, in: hush) {
                    target = .existing(existing.id)
                } else if let name = made.first(where: { $0.lowercased() == space.name.lowercased() }) {
                    target = .new(name)
                } else if hush.count + made.count < SpaceStore.limit {
                    made.append(space.name)
                    target = .new(space.name)
                } else {
                    leftOut.append(space.name)
                    continue
                }
                steps.append(Plan.Step(arcName: space.name, profile: space.profile, target: target, items: space.items, favorites: favorites,
                                       tabCount: count, history: historyTaken.insert(space.profile).inserted))
            }
            for index in steps.indices {
                guard case .new = steps[index].target else { continue }
                let same = steps.filter { $0.profile == steps[index].profile }
                let anchor = same.first { if case .existing = $0.target { true } else { false } } ?? same[0]
                if anchor.target != steps[index].target { steps[index].profileFrom = anchor.target }
            }
            return Plan(steps: steps, leftOut: leftOut, staying: staying)
        }
    }

    public struct Plan: Equatable, Sendable {
        public enum Target: Equatable, Sendable {
            case existing(String)
            case new(String)
        }

        public struct Step: Equatable, Sendable {
            public var arcName: String
            public var profile: String
            public var target: Target
            public var items: [PinnedItem]
            public var favorites: [Tab]
            public var tabCount: Int
            public var history: Bool
            // The Space whose profile a new Space shares, and nil for a Space with a profile of its own.
            public var profileFrom: Target? = nil
        }

        public var steps: [Step]
        public var leftOut: [String]
        public var staying: Staying
    }
}
