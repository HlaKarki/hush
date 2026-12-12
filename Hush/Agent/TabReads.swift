import Foundation
import HushCore

// hush-agent's tabs_list and history_search, which only read the user's own tabs and history and never touch a page.
extension AppController {
    func tabsReply(_ args: [String: JSON]) throws -> JSON {
        let query = args["space"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let picked: [Space]
        if let query {
            picked = [try spaces.named(query)]
        } else {
            picked = spaces.list
        }
        var count = 0
        var listed: [JSON] = []
        for space in picked {
            let list = sidebarList(space)
            count += list.pinned.count + list.open.count + list.archived.count
            let names = Names(lends: lendNames(spaceTabs[space.id]), shorts: ShortIDs.make(list.itemIDs), caller: args["run"]?.string)
            listed.append(["id": JSON(space.id), "name": JSON(space.name), "current": JSON(main.current?.space.id == space.id),
                           "shown": JSON(list.active), "favorites": .array(list.favorites.map { tabRow($0, names) }),
                           "pinned": .array(list.shelf.map { pinnedNode($0, names) }),
                           "open": .array(list.open.map { tabRow($0, names) }), "archived": .array(list.archived.map { tabRow($0, names) })])
        }
        agents.logRead(["event": "tabs_list", "space": JSON(query == nil ? nil : picked.first?.id), "rows": JSON(count),
                        "run": JSON(args["run"]?.string)])
        return ["spaces": .array(listed)]
    }

    // A Space the user hasn't opened this launch has no SpaceTabs yet, so its saved list stands in.
    func sidebarList(_ space: Space) -> TabList { spaceTabs[space.id]?.list ?? tabsFile.spaces[space.id] ?? TabList() }

    private struct Names {
        let lends: [String: Lends.Lend]
        let shorts: [String: String]
        let caller: String?
    }

    private func lendNames(_ tabs: SpaceTabs?) -> [String: Lends.Lend] {
        guard let tabs else { return [:] }
        return Dictionary(agents.lends.all.values.filter { tabs.list.tab($0.tab) != nil }.map { ($0.tab, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func tabRow(_ tab: Tab, _ names: Names) -> JSON {
        ["id": JSON(tab.id), "short": JSON(names.shorts[tab.id]), "title": JSON(tab.name ?? tab.title), "url": JSON(tab.url),
         "lent": JSON(names.lends[tab.id]?.name), "mode": JSON(names.lends[tab.id]?.access(for: names.caller))]
    }

    private func pinnedNode(_ item: PinnedItem, _ names: Names) -> JSON {
        switch item {
        case .tab(let tab): return tabRow(tab, names)
        case .folder(let folder):
            return ["folder": JSON(folder.name), "id": JSON(folder.id), "short": JSON(names.shorts[folder.id]),
                    "items": .array(folder.items.map { pinnedNode($0, names) })]
        }
    }

    func historyReply(_ args: [String: JSON]) async throws -> JSON {
        let query: String = try args.required("space")
        let space = try spaces.named(query)
        let text = args["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let days = args["days"]?.number.map { min(max($0, 1), 3650) }
        let limit = Int(min(max(args["limit"]?.number ?? 25, 1), 100))
        let profile = try await spaces.profileForAgent(of: space)
        let rows = await profile.searchHistory(text, since: days.map { Date().addingTimeInterval(-$0 * 86400) }, limit: limit)
        agents.logRead(["event": "history_search", "space": JSON(space.id), "text": JSON(text), "days": days.map { JSON($0) } ?? .null,
                        "rows": JSON(rows.count), "run": JSON(args["run"]?.string)])
        return ["space": JSON(space.name), "rows": .array(rows.map {
            ["url": JSON($0.url), "title": JSON($0.title), "visits": JSON($0.visits), "last": JSON($0.last.timeIntervalSince1970)]
        })]
    }
}
