import Foundation

public struct Tab: Codable, Equatable, Sendable {
    public var id: String
    public var url: String
    public var title: String
    // The user's own name for the tab, so a page's title change never touches it.
    public var name: String?
    // The page a pinned tab was pinned on, so closing the tab sends it back there.
    public var home: String?
    public var homeTitle: String?

    public init(id: String = UUID().uuidString, url: String, title: String = "") {
        self.id = id
        self.url = url
        self.title = title
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        url = try c.decode(String.self, forKey: .url)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name)
        home = try c.decodeIfPresent(String.self, forKey: .home)
        homeTitle = try c.decodeIfPresent(String.self, forKey: .homeTitle)
    }

    // Tabs pinned before homes existed take the page they're on, so nothing moves on the first launch.
    func homed(pinned: Bool) -> Tab {
        var tab = self
        if !pinned {
            tab.home = nil
            tab.homeTitle = nil
        } else if tab.home == nil {
            tab.home = url
            tab.homeTitle = title
        }
        return tab
    }

    public var label: String { name ?? (title.isEmpty ? URL(string: url)?.host() ?? url : title) }
    // The user's own name shows as typed, and a page's title shows without the site's name.
    public var rowTitle: String { name ?? TabTitle.tidy(label, host: URL(string: url)?.host()) }
}

public struct PinnedFolder: Equatable, Sendable {
    public var id: String
    public var name: String
    public var collapsed: Bool
    public var items: [PinnedItem]
    // "#RRGGBB" from the Space palette, and an icon stored the way a Space's is.
    public var color: String?
    public var icon: String?

    public init(id: String = UUID().uuidString, name: String, collapsed: Bool = false, items: [PinnedItem] = []) {
        self.id = id
        self.name = name
        self.collapsed = collapsed
        self.items = items
    }

    // Every tab inside in sidebar order, subfolders included.
    public var tabs: [Tab] { TabList.flatten(items) }
}

public struct FolderPlace: Equatable, Sendable {
    public var folder: PinnedFolder
    public var parent: String?
    public var index: Int
}

public enum PinnedItem: Equatable, Sendable {
    case tab(Tab)
    case folder(PinnedFolder)

    public var id: String {
        switch self {
        case .tab(let tab): tab.id
        case .folder(let folder): folder.id
        }
    }
}

// Where a move puts a tab or folder. A pinned index counts the folder's own items, nil is the top of the pinned section, and
// an index past the end puts the item last.
public enum TabPlace: Equatable, Sendable {
    case open(Int)
    case pinned(folder: String?, index: Int)
    case favorite(Int)
}

// One row of the pinned section as the sidebar lists it.
public struct ShelfLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case tab
        case folder(name: String, collapsed: Bool)
    }

    public let id: String
    public let kind: Kind
    public let depth: Int
    // A drop above the row lands at this folder and index, so the row says where it really sits.
    public let folder: String?
    public let index: Int

    public init(id: String, kind: Kind, depth: Int, folder: String?, index: Int) {
        self.id = id
        self.kind = kind
        self.depth = depth
        self.folder = folder
        self.index = index
    }
}

// tabs.json keeps the flat pinned list an older Hush reads, and this tree of ids beside it.
private enum LayoutNode: Codable {
    case tab(String)
    case folder(id: String, name: String, collapsed: Bool, color: String?, icon: String?, items: [LayoutNode])

    private enum Keys: String, CodingKey { case id, name, collapsed, color, icon, items }

    init(from decoder: Decoder) throws {
        if let id = try? decoder.singleValueContainer().decode(String.self) {
            self = .tab(id)
            return
        }
        let c = try decoder.container(keyedBy: Keys.self)
        self = .folder(id: try c.decode(String.self, forKey: .id), name: try c.decodeIfPresent(String.self, forKey: .name) ?? "",
                       collapsed: try c.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false,
                       // A color or icon Hush can't read costs only that field, never the folder.
                       color: (try? c.decodeIfPresent(String.self, forKey: .color)) ?? nil,
                       icon: (try? c.decodeIfPresent(String.self, forKey: .icon)) ?? nil,
                       items: try c.decodeIfPresent([LayoutNode].self, forKey: .items) ?? [])
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .tab(let id):
            var c = encoder.singleValueContainer()
            try c.encode(id)
        case .folder(let id, let name, let collapsed, let color, let icon, let items):
            var c = encoder.container(keyedBy: Keys.self)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(collapsed, forKey: .collapsed)
            try c.encodeIfPresent(color, forKey: .color)
            try c.encodeIfPresent(icon, forKey: .icon)
            try c.encode(items, forKey: .items)
        }
    }
}

// One Space's tabs as the sidebar shows them: pinned, then open tabs with the newest last, then the New Tab row.
// A split is a run of 2 to 4 tabs next to each other in one section, which the card shows side by side.
public struct TabList: Codable, Equatable, Sendable {
    public static let splitLimit = 4

    // The tiles above the pinned section. They keep a home like pinned tabs, so they count as pinned everywhere but the shelf.
    public private(set) var favorites: [Tab] = [] { didSet { flattenPinned() } }
    // The pinned section as a tree of tabs and folders.
    public private(set) var shelf: [PinnedItem] { didSet { flattenPinned() } }
    // Every favorite, then every pinned tab in sidebar order with folders opened out. The sidebar reads it for every row,
    // so it's kept flat and rebuilt only when the favorites or the shelf change.
    public private(set) var pinned: [Tab] = []
    private var shelfTabs: [Tab] { Array(pinned.dropFirst(favorites.count)) }
    public var open: [Tab]
    public var active: String?
    public private(set) var splits: [[String]]
    // Newest first, so the limit drops the oldest and the menu lists the latest.
    public private(set) var archived: [Tab] = []
    // Seconds each open tab had gone unseen when the file was saved, so a relaunch carries the count on.
    public var idle: [String: Double] = [:]

    public init(pinned: [Tab] = [], open: [Tab] = [], active: String? = nil, splits: [[String]] = []) {
        shelf = pinned.map { .tab($0.homed(pinned: true)) }
        self.open = open.map { $0.homed(pinned: false) }
        self.active = active
        self.splits = Self.valid(splits, sections: Self.sections(shelf) + [self.open.map(\.id)])
        flattenPinned()
    }

    private enum CodingKeys: String, CodingKey { case pinned, favorites, folders, open, active, splits, archived, idle }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let flat = (try c.decodeIfPresent([Tab].self, forKey: .pinned) ?? []).map { $0.homed(pinned: true) }
        // A layout Hush can't read costs only the folders, never the pinned tabs.
        let layout = (try? c.decodeIfPresent([LayoutNode].self, forKey: .folders)) ?? []
        var unplaced = Dictionary(flat.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A list Hush can't read costs only the tiles, and those tabs load as pinned.
        favorites = ((try? c.decodeIfPresent([String].self, forKey: .favorites)) ?? []).compactMap { unplaced.removeValue(forKey: $0) }
        var folderIDs = Set<String>()
        shelf = Self.build(layout, tabs: &unplaced, folders: &folderIDs)
        for tab in flat where unplaced.removeValue(forKey: tab.id) != nil { shelf.append(.tab(tab)) }
        open = (try c.decodeIfPresent([Tab].self, forKey: .open) ?? []).map { $0.homed(pinned: false) }
        active = try c.decodeIfPresent(String.self, forKey: .active)
        splits = Self.valid(try c.decodeIfPresent([[String]].self, forKey: .splits) ?? [], sections: Self.sections(shelf) + [open.map(\.id)])
        archived = (try c.decodeIfPresent([Tab].self, forKey: .archived) ?? []).map { $0.homed(pinned: false) }
        idle = try c.decodeIfPresent([String: Double].self, forKey: .idle) ?? [:]
        flattenPinned()
    }

    // A didSet never fires inside an init, so both inits call this last.
    private mutating func flattenPinned() { pinned = favorites + Self.flatten(shelf) }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pinned, forKey: .pinned)
        if !favorites.isEmpty { try c.encode(favorites.map(\.id), forKey: .favorites) }
        if !folders.isEmpty { try c.encode(Self.layout(shelf), forKey: .folders) }
        try c.encode(open, forKey: .open)
        try c.encodeIfPresent(active, forKey: .active)
        try c.encode(splits, forKey: .splits)
        try c.encode(archived, forKey: .archived)
        try c.encode(idle, forKey: .idle)
    }

    private static func build(_ nodes: [LayoutNode], tabs: inout [String: Tab], folders: inout Set<String>) -> [PinnedItem] {
        nodes.compactMap { node in
            switch node {
            case .tab(let id):
                return tabs.removeValue(forKey: id).map(PinnedItem.tab)
            case .folder(let id, let name, let collapsed, let color, let icon, let items):
                guard folders.insert(id).inserted else { return nil }
                var folder = PinnedFolder(id: id, name: name, collapsed: collapsed, items: build(items, tabs: &tabs, folders: &folders))
                folder.color = color
                folder.icon = icon
                return .folder(folder)
            }
        }
    }

    private static func layout(_ items: [PinnedItem]) -> [LayoutNode] {
        items.map { item in
            switch item {
            case .tab(let tab): .tab(tab.id)
            case .folder(let folder):
                .folder(id: folder.id, name: folder.name, collapsed: folder.collapsed, color: folder.color, icon: folder.icon,
                        items: layout(folder.items))
            }
        }
    }

    // A hand-edited or stale file can name splits the list no longer holds, so only whole runs in order survive.
    // A folder row between two tabs ends a section, so a split never spans one.
    private static func valid(_ splits: [[String]], sections: [[String]]) -> [[String]] {
        var seen = Set<String>()
        return splits.filter { run in
            guard (2...splitLimit).contains(run.count), Set(run).count == run.count, seen.isDisjoint(with: run),
                  let section = sections.first(where: { $0.contains(run[0]) }), let start = section.firstIndex(of: run[0]),
                  start + run.count <= section.count, Array(section[start..<start + run.count]) == run else { return false }
            seen.formUnion(run)
            return true
        }
    }

    private static func sections(_ items: [PinnedItem]) -> [[String]] {
        var result: [[String]] = []
        var run: [String] = []
        for item in items {
            switch item {
            case .tab(let tab):
                run.append(tab.id)
            case .folder(let folder):
                if !run.isEmpty { result.append(run) }
                run = []
                result += sections(folder.items)
            }
        }
        if !run.isEmpty { result.append(run) }
        return result
    }

    fileprivate static func flatten(_ items: [PinnedItem]) -> [Tab] {
        items.flatMap { item -> [Tab] in
            switch item {
            case .tab(let tab): [tab]
            case .folder(let folder): flatten(folder.items)
            }
        }
    }

    private static func locate(_ id: String, in items: [PinnedItem], folder: String?) -> (folder: String?, index: Int)? {
        for (index, item) in items.enumerated() {
            if item.id == id { return (folder, index) }
            if case .folder(let inner) = item, let found = locate(id, in: inner.items, folder: inner.id) { return found }
        }
        return nil
    }

    private static func contents(_ items: [PinnedItem], of folder: String?) -> [PinnedItem]? {
        guard let folder else { return items }
        for case .folder(let inner) in items {
            if inner.id == folder { return inner.items }
            if let found = contents(inner.items, of: folder) { return found }
        }
        return nil
    }

    // Runs body on the folder's items, or the top level's for nil, and gives nil when no such folder exists.
    private static func edit<T>(_ items: inout [PinnedItem], folder: String?, _ body: (inout [PinnedItem]) -> T) -> T? {
        guard let folder else { return body(&items) }
        for index in items.indices {
            guard case .folder(var inner) = items[index] else { continue }
            let result: T? = inner.id == folder ? body(&inner.items) : edit(&inner.items, folder: folder, body)
            if let result {
                items[index] = .folder(inner)
                return result
            }
        }
        return nil
    }

    private mutating func removeItem(_ id: String) -> PinnedItem? {
        guard let place = Self.locate(id, in: shelf, folder: nil) else { return nil }
        return Self.edit(&shelf, folder: place.folder) { $0.remove(at: place.index) }
    }

    @discardableResult
    private mutating func insertItem(_ item: PinnedItem, in folder: String?, at index: Int) -> Bool {
        Self.edit(&shelf, folder: folder) { items in items.insert(item, at: min(max(index, 0), items.count)) } != nil
    }

    @discardableResult
    private mutating func change(_ id: String, _ body: (inout Tab) -> Void) -> Bool {
        if let index = favorites.firstIndex(where: { $0.id == id }) {
            body(&favorites[index])
            return true
        }
        if let place = Self.locate(id, in: shelf, folder: nil) {
            return Self.edit(&shelf, folder: place.folder) { items -> Bool in
                guard case .tab(var tab) = items[place.index] else { return false }
                body(&tab)
                items[place.index] = .tab(tab)
                return true
            } ?? false
        }
        guard let index = open.firstIndex(where: { $0.id == id }) else { return false }
        body(&open[index])
        return true
    }

    private mutating func changeFolder(_ id: String, _ body: (inout PinnedFolder) -> Bool) -> Bool {
        guard let place = Self.locate(id, in: shelf, folder: nil) else { return false }
        return Self.edit(&shelf, folder: place.folder) { items -> Bool in
            guard case .folder(var folder) = items[place.index] else { return false }
            let changed = body(&folder)
            items[place.index] = .folder(folder)
            return changed
        } ?? false
    }

    public var order: [Tab] { pinned + open }

    // Every tab and folder the sidebar shows, which Claude's sidebar tools can name. Archived tabs aren't in the sidebar.
    public var itemIDs: [String] { pinned.map(\.id) + folders.map(\.id) + open.map(\.id) }

    public func tab(_ id: String) -> Tab? { pinned.first { $0.id == id } ?? open.first { $0.id == id } }

    public func isPinned(_ id: String) -> Bool { pinned.contains { $0.id == id } }

    public func isFavorite(_ id: String) -> Bool { favorites.contains { $0.id == id } }

    public mutating func open(_ tab: Tab) {
        open.append(tab.homed(pinned: false))
    }

    public func split(of id: String) -> [String]? { splits.first { $0.contains(id) } }

    // A folder has no place here, since only a tab is ever put back.
    public func place(of id: String) -> TabPlace? {
        if let index = favorites.firstIndex(where: { $0.id == id }) { return .favorite(index) }
        if let index = open.firstIndex(where: { $0.id == id }) { return .open(index) }
        guard folder(id) == nil, let found = Self.locate(id, in: shelf, folder: nil) else { return nil }
        return .pinned(folder: found.folder, index: found.index)
    }

    // The tab keeps its pinned URL on the way back, and a folder deleted since sends it to the end of the pinned section.
    public mutating func restore(_ tab: Tab, to place: TabPlace) {
        switch place {
        case .open(let index):
            insert(tab, pinned: false, at: index)
        case .favorite(let index):
            favorites.insert(tab.homed(pinned: true), at: min(max(index, 0), favorites.count))
        case .pinned(let parent, let index):
            let item = PinnedItem.tab(tab.homed(pinned: true))
            if !insertItem(item, in: parent, at: pastSplits(in: parent, at: index)) { shelf.append(item) }
        }
    }

    // The tab goes after the anchor's run.
    @discardableResult
    public mutating func join(_ id: String, to anchor: String) -> Bool {
        join(id, beside: split(of: anchor)?.last ?? anchor, after: true)
    }

    // A pinned tab never loses its pin, so joining an open target pins the target's run.
    @discardableResult
    public mutating func join(_ id: String, beside target: String, after: Bool) -> Bool {
        guard id != target, tab(id) != nil, tab(target) != nil, !isFavorite(id), !isFavorite(target) else { return false }
        let run = split(of: target) ?? [target]
        guard !run.contains(id), run.count < Self.splitLimit, let place = run.firstIndex(of: target) else { return false }
        leave(id)
        if isPinned(id), !isPinned(target) {
            for member in run { if let taken = take(member) { put(taken.tab, pinned: true, at: shelfTabs.count) } }
        }
        guard let taken = take(id) else { return false }
        put(taken.tab, beside: target, after: after)
        var grown = run
        grown.insert(id, at: place + (after ? 1 : 0))
        splits.removeAll { $0 == run }
        splits.append(grown)
        return true
    }

    // The tabs go in sidebar order, and each leaves the split it was in first.
    @discardableResult
    public mutating func makeSplit(_ ids: [String]) -> Bool {
        let run = order.map(\.id).filter(Set(ids).contains)
        guard run.count == Set(ids).count, (2...Self.splitLimit).contains(run.count), !run.contains(where: { isFavorite($0) }) else { return false }
        for id in run { separate(id) }
        for id in run.dropFirst() { join(id, to: run[0]) }
        return true
    }

    // A tab at either end of its run stays put, and one from the middle moves after the run so the rest stays together.
    public mutating func separate(_ id: String) {
        guard let run = split(of: id), let at = run.firstIndex(of: id) else { return }
        leave(id)
        guard at != 0, at != run.count - 1, let last = run.last, let taken = take(id) else { return }
        put(taken.tab, beside: last, after: true)
    }

    public mutating func dissolve(_ id: String) {
        splits.removeAll { $0.contains(id) }
    }

    private mutating func leave(_ id: String) {
        guard let index = splits.firstIndex(where: { $0.contains(id) }) else { return }
        splits[index].removeAll { $0 == id }
        if splits[index].count < 2 { splits.remove(at: index) }
    }

    private mutating func take(_ id: String) -> (tab: Tab, pinned: Bool, index: Int)? {
        if let index = favorites.firstIndex(where: { $0.id == id }) { return (favorites.remove(at: index), true, index) }
        if let index = shelfTabs.firstIndex(where: { $0.id == id }), case .tab(let tab)? = removeItem(id) { return (tab, true, index) }
        if let index = open.firstIndex(where: { $0.id == id }) { return (open.remove(at: index), false, index) }
        return nil
    }

    // A pinned index counts tabs in sidebar order, so the tab goes into the folder of the tab it lands before, and past the
    // last tab it goes at the end of the top level.
    private mutating func put(_ tab: Tab, pinned toPinned: Bool, at index: Int) {
        guard toPinned else { return open.insert(tab.homed(pinned: false), at: min(max(index, 0), open.count)) }
        let tabs = shelfTabs
        let item = PinnedItem.tab(tab.homed(pinned: true))
        if index < tabs.count, let place = Self.locate(tabs[max(index, 0)].id, in: shelf, folder: nil) {
            insertItem(item, in: place.folder, at: place.index)
        } else {
            shelf.append(item)
        }
    }

    private mutating func put(_ tab: Tab, beside target: String, after: Bool) {
        let offset = after ? 1 : 0
        if let place = Self.locate(target, in: shelf, folder: nil) {
            insertItem(.tab(tab.homed(pinned: true)), in: place.folder, at: place.index + offset)
        } else {
            let index = open.firstIndex { $0.id == target }.map { $0 + offset } ?? 0
            open.insert(tab.homed(pinned: false), at: index)
        }
    }

    // The index counts within the tab's own section, so reopen can put it back where it was.
    @discardableResult
    public mutating func remove(_ id: String) -> (tab: Tab, pinned: Bool, index: Int)? {
        if active == id { active = nil }
        leave(id)
        return take(id)
    }

    // An index inside a split moves past it, so a reopened tab never lands between two panes.
    public mutating func insert(_ tab: Tab, pinned toPinned: Bool, at index: Int) {
        let section = toPinned ? shelfTabs : open
        var at = index
        for run in splits {
            guard let start = section.firstIndex(where: { $0.id == run[0] }) else { continue }
            if at > start, at < start + run.count { at = start + run.count }
        }
        put(tab, pinned: toPinned, at: at)
    }

    // A pinned tab's copy has no place among the pinned, so it lands after the open tabs like any new tab. A split member's copy goes below the split.
    public mutating func insert(_ tab: Tab, below id: String) {
        let below = split(of: id)?.last ?? id
        let index = open.firstIndex { $0.id == below }.map { $0 + 1 } ?? open.count
        open.insert(tab.homed(pinned: false), at: index)
    }

    // A tab from another Space keeps its section and lands at that section's end.
    public mutating func place(_ tab: Tab, pinned toPinned: Bool) {
        insert(tab, pinned: toPinned, at: toPinned ? shelfTabs.count : open.count)
    }

    // The shown tab and a split's panes stay, so archiving never changes what's on screen or breaks a split.
    private var archivable: [Tab] { open.filter { $0.id != active && split(of: $0.id) == nil } }

    public func archiveDue(idle: [String: TimeInterval], after: TimeInterval) -> [String] {
        guard after > 0 else { return [] }
        return archivable.filter { (idle[$0.id] ?? 0) >= after }.map(\.id)
    }

    // Seconds until the soonest tab comes due, or nil when no tab can archive.
    public func nextArchive(idle: [String: TimeInterval], after: TimeInterval) -> TimeInterval? {
        guard after > 0 else { return nil }
        return archivable.map { max(0, after - (idle[$0.id] ?? 0)) }.min()
    }

    @discardableResult
    public mutating func archive(_ id: String, limit: Int) -> Bool {
        guard id != active, split(of: id) == nil, open.contains(where: { $0.id == id }), let taken = remove(id) else { return false }
        archived.insert(taken.tab, at: 0)
        archived = Array(archived.prefix(limit))
        idle[id] = nil
        return true
    }

    public mutating func unarchive(_ id: String) -> Tab? {
        guard let index = archived.firstIndex(where: { $0.id == id }) else { return nil }
        let tab = archived.remove(at: index)
        open(tab)
        return tab
    }

    public mutating func forgetArchived(url: String) -> [String] {
        let gone = archived.filter { $0.url == url }.map(\.id)
        archived.removeAll { $0.url == url }
        return gone
    }

    public func below(_ id: String) -> [String] {
        guard let index = open.firstIndex(where: { $0.id == id }) else { return [] }
        return open[(index + 1)...].map(\.id)
    }

    // The tab to show after this one goes: its split partner, else the tab the user used last, which lately lists newest first.
    // A group close skips the tabs going with it, so it never shows one it's about to close.
    public func next(after id: String, skipping gone: Set<String> = [], lately: [String]) -> String? {
        if let run = split(of: id), let at = run.firstIndex(of: id),
           let partner = run[(at + 1)...].first(where: { !gone.contains($0) }) ?? run[..<at].last(where: { !gone.contains($0) }) {
            return partner
        }
        return lately.first { $0 != id && !gone.contains($0) && tab($0) != nil }
    }

    // The index counts within the target place after the item leaves its old one. A tab that lands in the pinned section
    // pins, and a folder goes only somewhere in the pinned section outside itself.
    @discardableResult
    public mutating func move(_ id: String, to place: TabPlace) -> Bool {
        if case .pinned(let parent?, _) = place, folder(parent) == nil { return false }
        if let moving = folder(id) {
            guard case .pinned(let parent, let index) = place else { return false }
            if let parent, parent == id || Self.locate(parent, in: moving.items, folder: nil) != nil { return false }
            guard let item = removeItem(id) else { return false }
            return insertItem(item, in: parent, at: index)
        }
        let wasActive = active == id
        guard let removed = remove(id) else { return false }
        switch place {
        case .open(let index):
            insert(removed.tab, pinned: false, at: index)
        case .pinned(let parent, let index):
            insertItem(.tab(removed.tab.homed(pinned: true)), in: parent, at: pastSplits(in: parent, at: index))
        case .favorite(let index):
            favorites.insert(removed.tab.homed(pinned: true), at: min(max(index, 0), favorites.count))
        }
        if wasActive { active = id }
        return true
    }

    // A split moves as one, so its tabs stay side by side at the end of the folder and keep their split.
    @discardableResult
    public mutating func moveToFolder(_ id: String, _ folder: String) -> Bool {
        guard self.folder(folder) != nil, tab(id) != nil else { return false }
        for member in split(of: id) ?? [id] {
            guard let taken = take(member) else { continue }
            Self.edit(&shelf, folder: folder) { $0.append(.tab(taken.tab.homed(pinned: true))) }
        }
        return true
    }

    // An open first tab has no place among the pinned ones, so the folder goes at the end of the top level.
    @discardableResult
    public mutating func folderFromTabs(_ ids: [String], name: String, id: String = UUID().uuidString) -> String? {
        let tabs = ids.filter { tab($0) != nil && !isFavorite($0) }
        guard let first = tabs.first else { return nil }
        let place = Self.locate(first, in: shelf, folder: nil)
        addFolder(id: id, name: name, in: place?.folder, at: place?.index ?? .max)
        for tab in tabs where parent(of: tab) != id { moveToFolder(tab, id) }
        return id
    }

    private func pastSplits(in folder: String?, at index: Int) -> Int {
        guard let items = Self.contents(shelf, of: folder) else { return index }
        var at = index
        for run in splits {
            guard let start = items.firstIndex(where: { $0.id == run[0] }) else { continue }
            if at > start, at < start + run.count { at = start + run.count }
        }
        return at
    }

    public var folders: [PinnedFolder] {
        func walk(_ items: [PinnedItem]) -> [PinnedFolder] {
            items.flatMap { item -> [PinnedFolder] in
                guard case .folder(let folder) = item else { return [] }
                return [folder] + walk(folder.items)
            }
        }
        return walk(shelf)
    }

    public func folder(_ id: String) -> PinnedFolder? { folders.first { $0.id == id } }

    // The sidebar asks for every folder's count on each refresh, so one walk answers them all.
    public var folderTabCounts: [String: Int] {
        var counts: [String: Int] = [:]
        func walk(_ items: [PinnedItem]) -> Int {
            items.reduce(0) { total, item in
                guard case .folder(let folder) = item else { return total + 1 }
                let inside = walk(folder.items)
                counts[folder.id] = inside
                return total + inside
            }
        }
        _ = walk(shelf)
        return counts
    }

    // The folder that holds the tab or folder, nil at the top level.
    public func parent(of id: String) -> String? { Self.locate(id, in: shelf, folder: nil)?.folder }

    @discardableResult
    public mutating func addFolder(id: String = UUID().uuidString, name: String, in parent: String?, at index: Int) -> String {
        if !insertItem(.folder(PinnedFolder(id: id, name: name)), in: parent, at: pastSplits(in: parent, at: index)) {
            shelf.append(.folder(PinnedFolder(id: id, name: name)))
        }
        return id
    }

    // An empty name keeps the old one, so a folder never goes nameless.
    @discardableResult
    public mutating func renameFolder(_ id: String, to typed: String) -> Bool {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        return changeFolder(id) { folder in
            guard folder.name != name else { return false }
            folder.name = name
            return true
        }
    }

    @discardableResult
    public mutating func setCollapsed(_ id: String, _ collapsed: Bool) -> Bool {
        changeFolder(id) { folder in
            guard folder.collapsed != collapsed else { return false }
            folder.collapsed = collapsed
            return true
        }
    }

    public func folderPlace(of id: String) -> FolderPlace? {
        guard let folder = folder(id), let found = Self.locate(id, in: shelf, folder: nil) else { return nil }
        return FolderPlace(folder: folder, parent: found.folder, index: found.index)
    }

    // Nothing inside closes, so the folder's tabs and subfolders take its place in its parent.
    @discardableResult
    public mutating func separateFolder(_ id: String) -> FolderPlace? {
        guard let was = folderPlace(of: id), removeItem(id) != nil else { return nil }
        Self.edit(&shelf, folder: was.parent) { $0.insert(contentsOf: was.folder.items, at: was.index) }
        return was
    }

    @discardableResult
    public mutating func setFolderColor(_ id: String, _ hex: String?) -> Bool {
        changeFolder(id) { folder in
            guard folder.color != hex else { return false }
            folder.color = hex
            return true
        }
    }

    @discardableResult
    public mutating func setFolderIcon(_ id: String, _ text: String?) -> Bool {
        let icon = SpaceIcon.stored(text)
        return changeFolder(id) { folder in
            guard folder.icon != icon else { return false }
            folder.icon = icon
            return true
        }
    }

    // The user can move or unpin an item after a separate, so only what is still pinned goes back in, with what it holds now.
    @discardableResult
    public mutating func gather(_ was: FolderPlace) -> Bool {
        guard folder(was.folder.id) == nil else { return false }
        var folder = was.folder
        folder.items = was.folder.items.compactMap { removeItem($0.id) }
        if !insertItem(.folder(folder), in: was.parent, at: was.index) { shelf.append(.folder(folder)) }
        return true
    }

    // The user can reopen a tab before the Undo, so the folder comes back without anything the list already holds.
    @discardableResult
    public mutating func restoreFolder(_ was: FolderPlace) -> [String]? {
        let tabs = Set(pinned.map(\.id) + open.map(\.id)), folders = Set(self.folders.map(\.id))
        guard case .folder(let folder)? = Self.missing([.folder(was.folder)], tabs: tabs, folders: folders).first else { return nil }
        if !insertItem(.folder(folder), in: was.parent, at: was.index) { shelf.append(.folder(folder)) }
        return folder.tabs.map(\.id)
    }

    private static func missing(_ items: [PinnedItem], tabs: Set<String>, folders: Set<String>) -> [PinnedItem] {
        items.compactMap { item in
            switch item {
            case .tab(let tab):
                return tabs.contains(tab.id) ? nil : item
            case .folder(var folder):
                guard !folders.contains(folder.id) else { return nil }
                folder.items = missing(folder.items, tabs: tabs, folders: folders)
                return .folder(folder)
            }
        }
    }

    // The folder leaves with everything inside, so its tabs leave their splits and none of them stays the shown tab.
    @discardableResult
    public mutating func takeFolder(_ id: String) -> PinnedFolder? {
        guard let folder = folder(id) else { return nil }
        for tab in folder.tabs {
            if active == tab.id { active = nil }
            leave(tab.id)
        }
        _ = removeItem(id)
        return folder
    }

    // A folder from another Space goes last, where a pinned tab from another Space goes.
    public mutating func placeFolder(_ folder: PinnedFolder) {
        shelf.append(.folder(folder))
    }

    // Imported tabs go after the Space's own, and an address the Space already pins stays out, so a second import adds
    // nothing. The pinned section fills first, so an address that's both an Arc pin and an Arc favorite stays pinned.
    @discardableResult
    public mutating func adopt(_ items: [PinnedItem], favorites incoming: [Tab]) -> Int {
        var known = Set(pinned.map { Self.address($0.url) })
        var added = 0
        shelf = Self.merge(items, into: shelf, known: &known, added: &added)
        for tab in incoming where known.insert(Self.address(tab.url)).inserted {
            favorites.append(tab.homed(pinned: true))
            added += 1
        }
        return added
    }

    // Arc saves https://x.test/ where the user may have pinned https://x.test, so one trailing slash doesn't make a new address.
    private static func address(_ url: String) -> String { url.hasSuffix("/") ? String(url.dropLast()) : url }

    private static func merge(_ incoming: [PinnedItem], into items: [PinnedItem], known: inout Set<String>, added: inout Int) -> [PinnedItem] {
        var result = items
        for item in incoming {
            switch item {
            case .tab(let tab):
                guard known.insert(address(tab.url)).inserted else { continue }
                result.append(.tab(tab.homed(pinned: true)))
                added += 1
            case .folder(let folder):
                let same = result.firstIndex { if case .folder(let other) = $0 { other.name == folder.name } else { false } }
                if let same, case .folder(var other) = result[same] {
                    other.items = merge(folder.items, into: other.items, known: &known, added: &added)
                    result[same] = .folder(other)
                } else {
                    var fresh = folder
                    fresh.items = merge(folder.items, into: [], known: &known, added: &added)
                    if !fresh.items.isEmpty { result.append(.folder(fresh)) }
                }
            }
        }
        return result
    }

    // A Space made from this one starts with its pinned tabs and folders. Each copy is a new tab on its pinned page,
    // since the two Spaces' tabs live apart from then on.
    public func pinnedCopy() -> TabList {
        func fresh(_ tab: Tab) -> Tab {
            var copy = Tab(url: tab.home ?? tab.url, title: tab.homeTitle ?? tab.title)
            copy.name = tab.name
            return copy.homed(pinned: true)
        }
        func copied(_ items: [PinnedItem]) -> [PinnedItem] {
            items.map { item in
                switch item {
                case .tab(let tab):
                    return .tab(fresh(tab))
                case .folder(let folder):
                    var copy = PinnedFolder(name: folder.name, collapsed: folder.collapsed, items: copied(folder.items))
                    copy.color = folder.color
                    copy.icon = folder.icon
                    return .folder(copy)
                }
            }
        }
        var copy = TabList()
        copy.shelf = copied(shelf)
        return copy
    }

    // What every window of a Space holds in common: the tiles, pinned tabs and folders, each at its home page.
    public var shared: TabList {
        var copy = TabList()
        copy.favorites = favorites.map(Self.atHome)
        copy.shelf = Self.mapTabs(shelf, Self.atHome)
        return copy
    }

    // Every list edit asks this, so it compares in place instead of building two shared copies.
    public func sameShelf(as other: TabList) -> Bool {
        favorites.count == other.favorites.count && zip(favorites, other.favorites).allSatisfy(Self.sameShared)
            && Self.sameShared(shelf, other.shelf)
    }

    private static func sameShared(_ a: Tab, _ b: Tab) -> Bool {
        a.id == b.id && a.name == b.name && a.home == b.home && a.homeTitle == b.homeTitle
    }

    private static func sameShared(_ a: [PinnedItem], _ b: [PinnedItem]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { x, y in
            switch (x, y) {
            case (.tab(let t), .tab(let u)): sameShared(t, u)
            case (.folder(let f), .folder(let g)):
                f.id == g.id && f.name == g.name && f.collapsed == g.collapsed && f.color == g.color && f.icon == g.icon
                    && sameShared(f.items, g.items)
            default: false
            }
        }
    }

    // Each kept tab keeps the page it is on here, and each new one opens at its home.
    public mutating func takeShelf(from shared: TabList) -> (left: [String], arrived: [String]) {
        let before = pinned.map(\.id)
        let known = Dictionary(pinned.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let keep = { (tab: Tab) -> Tab in
            guard let old = known[tab.id] else { return tab }
            var kept = tab
            kept.url = old.url
            kept.title = old.title
            return kept
        }
        favorites = shared.favorites.map(keep)
        shelf = Self.mapTabs(shared.shelf, keep)
        let after = Set(pinned.map(\.id))
        open.removeAll { after.contains($0.id) }
        splits = Self.valid(splits, sections: Self.sections(shelf) + [open.map(\.id)])
        let left = before.filter { !after.contains($0) }
        if let shown = active, left.contains(shown) { active = nil }
        return (left, pinned.map(\.id).filter { !known.keys.contains($0) })
    }

    private static func atHome(_ tab: Tab) -> Tab {
        var home = tab
        if let page = tab.home {
            home.url = page
            home.title = tab.homeTitle ?? ""
        }
        return home
    }

    private static func mapTabs(_ items: [PinnedItem], _ body: (Tab) -> Tab) -> [PinnedItem] {
        items.map { (item: PinnedItem) -> PinnedItem in
            switch item {
            case .tab(let tab): return .tab(body(tab))
            case .folder(var folder):
                folder.items = mapTabs(folder.items, body)
                return .folder(folder)
            }
        }
    }

    // A closed folder hides what's inside except the shown tab or split, which shows one level under it, the way Arc
    // keeps the shown tab in view. all lists every row as if every folder were open.
    public func shelfLines(all: Bool = false) -> [ShelfLine] {
        var lines: [ShelfLine] = []
        let shown = active.map { split(of: $0) ?? [$0] } ?? []
        func walk(_ items: [PinnedItem], folder: String?, depth: Int, closedAt: Int?) {
            for (index, item) in items.enumerated() {
                switch item {
                case .tab(let tab):
                    if let closedAt {
                        if shown.contains(tab.id) {
                            lines.append(ShelfLine(id: tab.id, kind: .tab, depth: closedAt + 1, folder: folder, index: index))
                        }
                    } else {
                        lines.append(ShelfLine(id: tab.id, kind: .tab, depth: depth, folder: folder, index: index))
                    }
                case .folder(let inner):
                    if closedAt == nil {
                        lines.append(ShelfLine(id: inner.id, kind: .folder(name: inner.name, collapsed: inner.collapsed),
                                               depth: depth, folder: folder, index: index))
                    }
                    walk(inner.items, folder: inner.id, depth: depth + 1, closedAt: closedAt ?? (inner.collapsed && !all ? depth : nil))
                }
            }
        }
        walk(shelf, folder: nil, depth: 0, closedAt: nil)
        return lines
    }

    // A split pins and unpins as one, so its tabs keep their section and their order.
    public mutating func togglePin(_ id: String) {
        let toPinned = !isPinned(id)
        for (offset, member) in (split(of: id) ?? [id]).enumerated() {
            guard let taken = take(member) else { continue }
            put(taken.tab, pinned: toPinned, at: toPinned ? shelfTabs.count : offset)
        }
    }

    public mutating func update(_ id: String, url: String, title: String) {
        change(id) { tab in
            tab.url = url
            tab.title = title
        }
    }

    // A name equal to what the row shows changes nothing, so Return on an untouched field never freezes the page's title.
    @discardableResult
    public mutating func rename(_ id: String, to typed: String) -> Bool {
        guard let tab = tab(id) else { return false }
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? nil : trimmed
        guard name != tab.name, trimmed != tab.rowTitle else { return false }
        return change(id) { $0.name = name }
    }

    public func isAway(_ id: String) -> Bool {
        pinned.first(where: { $0.id == id }).map(isAway) ?? false
    }

    // A row already holds its tab, so the sidebar asks the tab and skips the scan by id.
    public func isAway(_ tab: Tab) -> Bool {
        guard let home = tab.home else { return false }
        return tab.url != home
    }

    @discardableResult
    public mutating func goHome(_ id: String) -> Bool {
        guard let tab = pinned.first(where: { $0.id == id }), let home = tab.home else { return false }
        let title = tab.homeTitle ?? ""
        guard tab.url != home || tab.title != title else { return false }
        return change(id) { tab in
            tab.url = home
            tab.title = title
        }
    }

    @discardableResult
    public mutating func setHome(_ id: String) -> Bool {
        guard let tab = pinned.first(where: { $0.id == id }), tab.home != tab.url || tab.homeTitle != tab.title else { return false }
        return change(id) { tab in
            tab.home = tab.url
            tab.homeTitle = tab.title
        }
    }
}

public struct TabsFile: Codable, Equatable, Sendable {
    public var version = 1
    public var active: String?
    public var spaces: [String: TabList]
    public var sidebarWidth: Double?
    public var window: WindowFrame?
    public var archiveAfter: Double?
    // Links from other apps open as tabs unless the user turned Little windows on, so nil means off.
    public var littleLinks: Bool?
    // The window's one order of favorite tiles by tab id. Each favorite stays in its own Space's list.
    public var favorites: [String]?
    // Each Space's closed window from the last quit, kept until that Space opens and restores it.
    public var sessions: [String: SavedSession]?
    // The Little windows open at the last save, oldest first.
    public var littles: [SavedLittle]?
    // Where the user last left a Little window and a private window, which a new one of that kind opens at.
    public var littleFrame: WindowFrame?
    public var privateFrame: WindowFrame?

    public init(active: String? = nil, spaces: [String: TabList] = [:]) {
        self.active = active
        self.spaces = spaces
    }
}

public enum TabStore {
    // A broken file costs the user only the tab list, never the launch, so it loads as empty plus the reason.
    public static func load(from url: URL) -> (file: TabsFile, problem: String?) {
        guard let data = try? Data(contentsOf: url) else { return (TabsFile(), nil) }
        guard let file = try? JSONDecoder().decode(TabsFile.self, from: data) else {
            return (TabsFile(), "\(url.lastPathComponent) isn't valid, so Hush is starting with no saved tabs")
        }
        return (file, nil)
    }

    public static func save(_ file: TabsFile, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(file).write(to: url, options: .atomic)
    }

    // One copy per day Hush launched, taken before the launch changes anything, so a week of sidebars can come back.
    @discardableResult
    public static func backUp(_ url: URL, into folder: URL, today: Date, keep: Int = 7, calendar: Calendar = Calendar(identifier: .gregorian)) throws -> Bool {
        let files = FileManager.default
        let day = calendar.dateComponents([.year, .month, .day], from: today)
        let name = String(format: "tabs-%04d-%02d-%02d.json", day.year ?? 0, day.month ?? 0, day.day ?? 0)
        let copy = folder.appending(path: name)
        guard !files.fileExists(atPath: copy.path) else { return false }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.copyItem(at: url, to: copy)
        let copies = try files.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("tabs-") && $0.hasSuffix(".json") }.sorted()
        for old in copies.dropLast(keep) { try files.removeItem(at: folder.appending(path: old)) }
        return true
    }
}
