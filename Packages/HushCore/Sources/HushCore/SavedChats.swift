import Foundation

// The Ask Claude chats in chats.json, so a quit, an update or a crash keeps them.
public struct SavedChats: Codable, Equatable, Sendable {
    public static let version = 1
    public static let limit = 50

    public enum Unreadable: Error, Equatable { case newer(Int) }

    // A chat is about the page it was asked on, so it keeps that tab and how the page read then.
    public struct Origin: Codable, Equatable, Sendable {
        public let tab: String
        public let space: String
        public let title: String
        public let site: String?

        public init(tab: String, space: String, title: String, site: String?) {
            self.tab = tab
            self.space = space
            self.title = title
            self.site = site
        }
    }

    public struct Chat: Codable, Equatable, Sendable {
        // The chat is ask:<number>, and its folders carry the number too.
        public var number: Int
        public var space: String
        public var spaceName: String
        public var origin: Origin?
        public var created: Date
        // When the user or a repeat last asked it something, which decides the chats that stay.
        public var used: Date
        // The name the user gave the chat, nil for the question's own title, and whether it sits under Pinned.
        // Both nil in an older file, so it reads and writes as it was.
        public var title: String?
        public var pinned: Bool?
        public var run: ClaudeRun
        public var pick: String?
        // The effort the user picked for the chat's next turns, nil for no --effort flag, so an older file reads and writes as it was.
        public var effort: String?
        public var unread: Bool
        public var script: String?
        public var steps: [JSON]
        public var actedInTab: Bool
        public var frames: [RecordedFrame]
        // The tabs the user added to the chat, nil for a chat on its own tab alone, so an older file reads and writes as it was.
        public var tabs: [ChatTab]?
        // True for a chat copied in from the earlier Chromium build, whose claude session sits under that build's folder, so it takes no new turn.
        // Nil for every other chat, so an older file reads and writes as it was.
        public var imported: Bool?

        public init(number: Int, space: String, spaceName: String, origin: Origin?, created: Date, used: Date, run: ClaudeRun,
                    pick: String? = nil, effort: String? = nil, unread: Bool = false, script: String? = nil, steps: [JSON] = [],
                    actedInTab: Bool = false, frames: [RecordedFrame] = [], tabs: [ChatTab]? = nil, imported: Bool? = nil,
                    title: String? = nil, pinned: Bool? = nil) {
            self.number = number
            self.space = space
            self.spaceName = spaceName
            self.origin = origin
            self.created = created
            self.used = used
            self.title = title
            self.pinned = pinned
            self.run = run
            self.pick = pick
            self.effort = effort
            self.unread = unread
            self.script = script
            self.steps = steps
            self.actedInTab = actedInTab
            self.frames = frames
            self.tabs = tabs
            self.imported = imported
        }
    }

    public var version = SavedChats.version
    // The highest number a chat ever had, so a new chat never takes an old chat's name, folder or banner.
    public var last: Int
    public var chats: [Chat]
    // Each tab's chat by number, with "" for the chat asked with no tab shown.
    public var tabs: [String: Int]
    public var repeats: [String: Int]
    // Each tab whose panel the user left open, with the question typed there and not sent.
    public var panels: [String: String]
    // The tabs the user added on a tab that has no chat yet, kept beside that tab's unsent question.
    public var panelTabs: [String: [ChatTab]]?
    // The model and effort the user picked on the empty panel, which every chat started from it takes. Nil follows the account.
    public var pick: String?
    public var effort: String?

    public init(last: Int = 0, chats: [Chat] = [], tabs: [String: Int] = [:], repeats: [String: Int] = [:], panels: [String: String] = [:],
                panelTabs: [String: [ChatTab]]? = nil, pick: String? = nil, effort: String? = nil) {
        self.last = last
        self.chats = chats
        self.tabs = tabs
        self.repeats = repeats
        self.panels = panels
        self.panelTabs = panelTabs
        self.pick = pick
        self.effort = effort
    }

    // Sorted keys give the same bytes for the same chats, so a save can tell that nothing changed.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decoded(_ data: Data) throws -> SavedChats {
        let file = try JSONDecoder().decode(SavedChats.self, from: data)
        guard file.version <= version else { throw Unreadable.newer(file.version) }
        return file
    }

    // What a launch takes from the file. A pinned chat stays however old it is, and the newest unpinned ones fill the
    // limit, since the user pinned a chat so a launch never loses it.
    public func restored(limit: Int = SavedChats.limit) -> (kept: SavedChats, dropped: [Int]) {
        var seen: Set<Int> = []
        let unique = chats.filter { seen.insert($0.number).inserted }
        let pinned = Set(unique.filter { $0.pinned == true }.map(\.number))
        let newest = Set(unique.filter { $0.pinned != true }.sorted { ($0.used, $0.number) > ($1.used, $1.number) }
            .prefix(limit).map(\.number))
        let keptNumbers = pinned.union(newest)
        var kept = self
        kept.chats = unique.filter { keptNumbers.contains($0.number) }.map { chat in
            var chat = chat
            chat.run.stopped(at: nil)
            return chat
        }
        kept.tabs = tabs.filter { keptNumbers.contains($0.value) }
        kept.repeats = repeats.filter { keptNumbers.contains($0.value) }
        kept.last = max(last, seen.max() ?? 0)
        return (kept, unique.map(\.number).filter { !keptNumbers.contains($0) })
    }
}
