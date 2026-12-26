import AppKit
import HushCore

@MainActor
protocol SidebarSource: AnyObject {
    var spaces: Spaces! { get }
    var spaceTabs: [String: SpaceTabs] { get }
    var current: SpaceTabs? { get }
    var front: (tabs: SpaceTabs, id: String)? { get }
    var claudeTask: String? { get }
    var favoriteTiles: [(id: String, home: Space)] { get }
    var downloads: DownloadList { get }
    var agents: AgentHost! { get }
    var runs: ClaudeRuns! { get }
    var isPrivate: Bool { get }
    func tabList(of space: String) -> TabList?
    func favoriteIcon(_ id: String) -> NSImage?
}

@MainActor
final class SidebarModelBuilder {
    private unowned let host: SidebarSource
    let rowTitles = RowTitles()
    var shown: SidebarMedia?

    init(host: SidebarSource) { self.host = host }

    func refreshMedia() { shown = mediaRow() }

    // A Space this window hasn't opened has no pages, so a swipe's look at it shows its saved rows with no icons.
    func model(for space: Space) -> SidebarModel {
        let tabs = host.spaceTabs[space.id]
        let list = tabs?.list ?? host.tabList(of: space.id)
        func row(_ tab: Tab, pinned: Bool) -> SidebarRow {
            sidebarRow(tab, owner: tabs, list: list, pinned: pinned, icon: tabs?.icons[tab.id])
        }
        let tiles = favoriteRows()
        let spaceRows = host.spaces.list.enumerated().map { index, space in
            SidebarSpace(id: space.id, name: space.name, color: SpaceColor.color(for: space, at: index),
                         colorName: SpaceColor.name(for: space, at: index), icon: space.icon, removable: space.id != host.spaces.general.id)
        }
        let shelf = list?.shelfLines() ?? []
        let pinned = Dictionary((list?.pinned ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let counts = list?.folderTabCounts ?? [:]
        let kept = Dictionary((list?.folders ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let folders = (list?.shelfLines(all: true) ?? []).compactMap { line -> SidebarFolder? in
            guard case .folder(let name, _) = line.kind else { return nil }
            let hex = kept[line.id]?.color
            return SidebarFolder(id: line.id, name: name, depth: line.depth, tabs: counts[line.id] ?? 0, color: hex.flatMap(SpaceColor.parse),
                                 colorName: hex.flatMap(SpaceColor.name(hex:)), icon: kept[line.id]?.icon)
        }
        // Claude's page takes the card, so the user's own tab stops reading as the shown one and the Claude row takes the raise.
        let active = host.claudeTask != nil ? nil : tabs != nil && tabs === host.current ? host.front?.id : list?.active
        return SidebarModel(favorites: tiles, pinned: shelf.compactMap { line in line.kind == .tab ? pinned[line.id].map { row($0, pinned: true) } : nil },
                            open: (list?.open ?? []).map { row($0, pinned: false) }, shelf: shelf, folders: folders,
                            active: active, splits: list?.splits ?? [], spaces: spaceRows,
                            space: space.id, downloads: host.downloads.rows, ring: host.downloads.ring, media: shown, claude: claudeRows())
    }

    func sidebarRow(_ tab: Tab, owner: SpaceTabs?, list: TabList?, pinned: Bool, icon: NSImage?, home: String? = nil) -> SidebarRow {
        let page = owner?.pages[tab.id]
        let lend = host.agents.lends.lend(forTab: tab.id)
        let title = rowTitles.title(of: tab)
        return SidebarRow(id: tab.id, title: title, icon: icon, loaded: page != nil,
                          lent: lend?.name, acts: lend?.mode == .actions, drives: lend?.drive.glows == true,
                          waits: lend?.waits, handTitle: lend?.drive.handTitle, doing: lend?.doing, audio: page?.audio,
                          away: pinned && list?.isAway(tab) == true, tip: title == tab.label ? nil : tab.label, home: home)
    }

    // A Space that hasn't loaded has no pages, so its tile takes the title from tabs.json and the icon from the kept PNG.
    func favoriteRows() -> [SidebarRow] {
        host.favoriteTiles.compactMap { tile -> SidebarRow? in
            guard let list = host.tabList(of: tile.home.id), let tab = list.tab(tile.id) else { return nil }
            let owner = host.spaceTabs[tile.home.id]
            return sidebarRow(tab, owner: owner, list: list, pinned: true, icon: owner?.icons[tab.id] ?? host.favoriteIcon(tab.id), home: tile.home.id)
        }
    }

    func claudeRows() -> [SidebarClaudeRow] {
        if host.isPrivate { return [] }
        // A chat shows its own work in its panel, so only a task from an agent outside Hush gets a row while it just runs.
        let live = host.agents.live.values.filter { $0.ask != nil || $0.waiting || host.claudeTask == $0.record.name || $0.run.flatMap(host.runs.run) == nil }
        return (live + host.agents.done.values)
            .sorted { a, b in
                let left = (a.ask == nil && !a.waiting ? 1 : 0, a.record.name), right = (b.ask == nil && !b.waiting ? 1 : 0, b.record.name)
                return left < right
            }
            .map(claudeRow)
    }

    func mediaRow() -> SidebarMedia? {
        var onScreen: Set<String> = []
        if let front = host.front { onScreen = Set(front.tabs.list.split(of: front.id) ?? [front.id]) }
        var newest: (space: String, tab: String, tabs: SpaceTabs, page: HushPage)?
        for (spaceID, tabs) in host.spaceTabs {
            for (id, page) in tabs.pages where page.mediaPlaying != nil && page.hasMediaPlayer && page.pip == nil {
                guard !onScreen.contains(id) else { continue }
                guard page.mediaStarted >= (newest?.page.mediaStarted ?? .distantPast) else { continue }
                newest = (spaceID, id, tabs, page)
            }
        }
        guard let newest else { return nil }
        let skips = newest.page.mediaSkips
        let title = newest.tabs.list.tab(newest.tab)?.rowTitle ?? newest.page.title ?? ""
        return SidebarMedia(tab: newest.tab, space: newest.space, title: title,
                            icon: newest.tabs.icons[newest.tab], playing: newest.page.mediaPlaying == true,
                            previous: skips.previous, next: skips.next)
    }

    func claudeRow(_ task: AgentHost.LiveTask) -> SidebarClaudeRow {
        let title = task.run.flatMap { host.runs.run($0)?.shownTitle } ?? task.record.name
        return SidebarClaudeRow(task: task.record.name, title: title, needsYou: task.ask != nil || task.waiting, waiting: task.waiting,
                                shown: host.claudeTask == task.record.name, working: task.atWork, doing: task.atWork ? task.doing : nil,
                                yours: task.paused != nil && task.ask == nil, done: task.isDone)
    }
}
