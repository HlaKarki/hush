import AppKit
import HushCore

// hush-agent's tools that change the user's Spaces and sidebars. A delete or a remove waits for the user's OK in the permission prompt,
// and every check runs before the first write, so a refused call changes nothing.
extension AppController {
    // A Space picks its profile once, so from is required: "new" for a profile of its own, or the Space whose profile it shares.
    func spaceCreate(_ args: [String: JSON]) async throws -> JSON {
        let name = args["name"]?.string ?? ""
        if case .failure(let problem) = SpaceStore.added(spaces.list, name: name, color: "") { throw badName(problem) }
        let hex = try paletteHex(args)
        let icon = try iconArg(args)
        let sites = try siteList(args)
        guard spaces.list.count < SpaceStore.limit else {
            throw ControlFailure("space_limit", "Hush keeps at most \(SpaceStore.limit) Spaces, one per Ctrl+number, so one has to go first")
        }
        guard let from = args["from"]?.string, !from.isEmpty else {
            throw ControlFailure("bad_args", "pass from: \"new\" for a profile of its own, or a Space whose profile the new Space shares")
        }
        let source = from == "new" ? nil : spaces.find(from)
        guard from == "new" || source != nil else { throw ControlFailure("no_space", "no Space \(from)") }
        let pinned = args["pinned"]?.bool ?? false
        guard !pinned || source != nil else { throw ControlFailure("bad_args", "pinned copies a Space's pinned tabs, so from has to name a Space") }
        let space: Space
        do {
            space = try await makeSpace(name, color: hex ?? SpaceColor.unused(in: spaces.list), from: source, pinned: pinned)
        } catch let problem as SpaceNameProblem {
            throw badName(problem)
        } catch {
            throw ControlFailure("profile_failed", "\(source?.name ?? from)'s profile didn't load: \(error)")
        }
        if let icon { spaces.setIcon(space.id, icon) }
        let took = sites.map { claim($0, for: space.id) } ?? []
        MainMenu.refreshSpaces(spaces.list)
        refreshSidebar()
        logEdit("space_create", space: space.id, items: 1, outcome: "done", args)
        return ["space": spaceRow(space.id), "took": .array(took)]
    }

    func spaceUpdate(_ args: [String: JSON]) throws -> JSON {
        let space = try editedSpace(args)
        let name = args["name"]?.string
        let icon = try iconArg(args)
        let hex = try paletteHex(args)
        let sites = try siteList(args)
        guard name != nil || icon != nil || hex != nil || sites != nil else {
            throw ControlFailure("nothing_to_change", "pass a name, color, icon or sites to change")
        }
        if let name, case .failure(let problem) = SpaceStore.renamed(spaces.list, id: space.id, to: name) { throw badName(problem) }
        if let name { _ = spaces.rename(space.id, name) }
        if let hex { setSpaceColor(space.id, hex) }
        if let icon { spaces.setIcon(space.id, icon) }
        let took = sites.map { claim($0, for: space.id) } ?? []
        MainMenu.refreshSpaces(spaces.list)
        refreshSidebar()
        logEdit("space_update", space: space.id, items: 1, outcome: "done", args)
        return ["space": spaceRow(space.id), "took": .array(took)]
    }

    func spaceDelete(_ args: [String: JSON]) async throws -> JSON {
        let space = try editedSpace(args)
        guard space.id != spaces.general.id else {
            throw ControlFailure("general_stays", "General holds the user's first sign-ins and Hush always keeps it")
        }
        guard agents.liveTasks(in: space.id).isEmpty else {
            throw ControlFailure("space_busy", "\(space.name) has live agent tasks, so end them with task_end first")
        }
        let others = spaces.sharing(space.id).map(\.name)
        let line = others.isEmpty ? "Delete the Space \(space.name), with its tabs, sign-ins and history"
            : "Delete the Space \(space.name) and its tabs, while its sign-ins and history stay with \(Prose.and(others))"
        let ask = ClaudeAsk(lines: [("trash", line)], button: "Delete Space")
        try await askUser(ask, about: space, event: "space_delete", items: 1, args)
        await removeSpace(space.id, in: main)
        guard !spaces.list.contains(where: { $0.id == space.id }) else {
            throw ControlFailure("space_busy", "\(space.name) got a live agent task while the user answered, so it stays")
        }
        logEdit("space_delete", space: space.id, items: 1, outcome: "done", args)
        return ["deleted": JSON(space.name)]
    }

    func sidebarAdd(_ args: [String: JSON]) throws -> JSON {
        let space = try editedSpace(args)
        let list = sidebarList(space)
        let url = args["url"]?.string
        let folderName = args["folder_name"]?.string
        guard (url == nil) != (folderName == nil) else {
            throw ControlFailure("bad_args", "pass a url for a tab or a folder_name for a folder, and not both")
        }
        let parent = try args["folder"]?.string.map { try folderID($0, in: list) }
        let index = indexArg(args)
        let place = args["where"]?.string ?? "pinned"
        let id = UUID().uuidString
        if let folderName {
            let name = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw ControlFailure("bad_name", "a folder needs a name") }
            guard place == "pinned" else { throw ControlFailure("bad_place", "a folder lives in the pinned section, so leave where out or pass pinned") }
            try changeSidebar(space) { $0.addFolder(id: id, name: name, in: parent, at: index ?? .max) }
        } else {
            guard let address = url.flatMap(URL.init(string:)), ["http", "https"].contains(address.scheme?.lowercased() ?? ""),
                  address.host() != nil else { throw ControlFailure("bad_url", "url must be an http or https address") }
            let target: TabPlace
            switch place {
            case "favorites":
                guard parent == nil else { throw ControlFailure("bad_place", "a favorite can't go in a folder") }
                target = .favorite(index ?? .max)
            case "pinned":
                target = .pinned(folder: parent, index: index ?? .max)
            case "open":
                guard parent == nil else { throw ControlFailure("bad_place", "an open tab can't go in a folder, so pin it there") }
                target = .open(index ?? .max)
            default:
                throw ControlFailure("bad_place", "where must be favorites, pinned or open")
            }
            let tab = Tab(id: id, url: address.absoluteString, title: args["title"]?.string ?? "")
            try changeSidebar(space) { list in
                list.open(tab)
                guard list.move(id, to: target) else { throw ControlFailure("bad_place", "the tab can't go there") }
            }
        }
        logEdit("sidebar_add", space: space.id, items: 1, outcome: "done", args)
        return itemRow(id, in: space)
    }

    func sidebarUpdate(_ args: [String: JSON]) throws -> JSON {
        let space = try editedSpace(args)
        let list = sidebarList(space)
        let id = try itemID(try args.required("item"), in: list)
        let name = args["name"]?.string
        let moves = args["where"] != nil || args["folder"] != nil || args["index"] != nil
        guard name != nil || moves else { throw ControlFailure("nothing_to_change", "pass a name, where, folder or index to change") }
        let folder = list.folder(id) != nil
        if folder, let name, name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ControlFailure("bad_name", "a folder needs a name")
        }
        let target = moves ? try movePlace(args, for: id, in: list) : nil
        try changeSidebar(space) { list in
            if let name { _ = folder ? list.renameFolder(id, to: name) : list.rename(id, to: name) }
            if let target, !list.move(id, to: target) {
                throw ControlFailure("bad_place", folder ? "a folder moves only within the pinned section and never into itself"
                                                         : "the tab can't go there")
            }
        }
        logEdit("sidebar_update", space: space.id, items: 1, outcome: "done", args)
        return itemRow(id, in: space)
    }

    func sidebarRemove(_ args: [String: JSON]) async throws -> JSON {
        let space = try editedSpace(args)
        guard case .array(let given)? = args["items"], (1...50).contains(given.count) else {
            throw ControlFailure("bad_args", "items must list 1 to 50 ids from tabs_list")
        }
        let list = sidebarList(space)
        var ids: [String] = []
        for entry in given {
            guard let text = entry.string else { throw ControlFailure("bad_args", "items must be ids from tabs_list") }
            let id = try itemID(text, in: list)
            if !ids.contains(id) { ids.append(id) }
        }
        var lines = ids.prefix(4).map { removeLine($0, in: list) }
        if ids.count > 4 { lines.append(("ellipsis", "and \(ids.count - 4) more")) }
        try await askUser(ClaudeAsk(lines: lines, button: "Remove"), about: space, event: "sidebar_remove", items: ids.count, args)
        // The user can close a tab while the ask waits, so only what's still there goes.
        let now = sidebarList(space)
        let tabs = ids.filter { now.tab($0) != nil }
        let folders = ids.filter { now.folder($0) != nil }
        if let live = spaceTabs[space.id] {
            for id in tabs { if let page = live.pages[id] { agents.lends.pageClosed(page) } }
            var outcome: (next: String?, wasActive: Bool) = (nil, false)
            let remove = { outcome = live.remove(tabs, folders: folders) }
            if live === main.current, let rows = main.shell?.sidebar.list { rows.gliding(.close, remove) } else { remove() }
            if outcome.wasActive, live === main.current { main.shownTabRemoved(outcome.next) }
        } else {
            main.editSaved(space.id) { list in
                for id in tabs { list.remove(id) }
                for id in folders { list.separateFolder(id) }
            }
        }
        logEdit("sidebar_remove", space: space.id, items: tabs.count + folders.count, outcome: "done", args)
        return ["removed": JSON(tabs.count + folders.count)]
    }

    // MARK: The user's OK

    // One ask waits at a time, and the banner goes with the ask however it ends.
    private func askUser(_ ask: ClaudeAsk, about space: Space, event: String, items: Int, _ args: [String: JSON]) async throws {
        guard main.permissionPrompt != nil else { throw ControlFailure("no_window", "Hush has no main window to ask the user in") }
        guard waitingAsk == nil else {
            throw ControlFailure("ask_waiting", "the user hasn't answered Claude's last ask yet, so wait for that one")
        }
        let wait = AgentInbox.waitSeconds(args, default: 120)
        var ask = ask
        // Only a chat that still runs can show the ask, so any other caller's ask goes to the page's prompt.
        ask.run = args["run"]?.string.flatMap { runs.run($0)?.model.state == .running ? $0 : nil }
        let gate = AskGate()
        let allowed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool?, Never>) in
            gate.continuation = continuation
            waitingAsk = (ask, { gate.finish($0) })
            gate.timer = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.main.answerAsk(nil)
            }
            main.askChanged(fresh: true)
            notifier.post(edit: space.name, lines: ask.lines.map(\.text))
        }
        notifier.withdrawEdit()
        switch allowed {
        case true?:
            return
        case false?:
            logEdit(event, space: space.id, items: items, outcome: "rejected", args)
            throw ControlFailure("rejected", "the user said no, so nothing changed")
        case nil:
            logEdit(event, space: space.id, items: items, outcome: "not_answered", args)
            throw ControlFailure("not_answered", "the user didn't answer in \(Int(wait)) s, so nothing changed")
        }
    }

    // MARK: Spaces

    private func editedSpace(_ args: [String: JSON]) throws -> Space {
        let query: String = try args.required("space")
        return try spaces.named(query)
    }

    private func badName(_ problem: SpaceNameProblem) -> ControlFailure {
        switch problem {
        case .empty: ControlFailure("bad_name", "a Space needs a name")
        case .taken(let other): ControlFailure("bad_name", "another Space is already named \(other)")
        }
    }

    private func paletteHex(_ args: [String: JSON]) throws -> String? {
        guard let typed = args["color"]?.string else { return nil }
        let wanted = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let color = SpaceColor.palette.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) else {
            throw ControlFailure("bad_color", "no color \(typed), the colors are \(SpaceColor.palette.map(\.name).joined(separator: ", "))")
        }
        return color.hex
    }

    private func iconArg(_ args: [String: JSON]) throws -> String? {
        guard let icon = args["icon"]?.string else { return nil }
        guard SpaceIcon.fits(icon) else {
            throw ControlFailure("unknown_icon", "no icon \(icon), pass one emoji or letter, or one of Hush's icons: "
                                 + SpaceIcon.glyphs.map(\.id).joined(separator: ", "))
        }
        return icon
    }

    private func siteList(_ args: [String: JSON]) throws -> [String]? {
        guard let given = args["sites"] else { return nil }
        guard case .array(let entries) = given, entries.allSatisfy({ $0.string != nil }) else {
            throw ControlFailure("bad_args", "sites must be a list of sites, like [\"example.edu\"]")
        }
        return SiteList.parse(entries.compactMap(\.string).joined(separator: " "))
    }

    // The list replaces the Space's sites, and each site leaves every other Space, the way Always Open In does.
    private func claim(_ sites: [String], for id: String) -> [JSON] {
        var took: [JSON] = []
        for other in spaces.list where other.id != id {
            for site in other.sites where sites.contains(SiteList.parse(site).first ?? site) {
                took.append(["site": JSON(site), "from": JSON(other.name)])
            }
        }
        spaces.setSites(id, [])
        for site in sites { spaces.claimSite(site, for: id) }
        return took
    }

    private func spaceRow(_ id: String) -> JSON {
        guard let index = spaces.list.firstIndex(where: { $0.id == id }) else { return .null }
        let space = spaces.list[index]
        return ["id": JSON(space.id), "name": JSON(space.name),
                "color": JSON(SpaceColor.name(for: space, at: index) ?? SpaceColor.hex(for: space, at: index)),
                "icon": JSON(space.icon), "sites": .array(space.sites.map { JSON($0) }),
                "sharesWith": .array(spaces.sharing(id).map { JSON($0.id) })]
    }

    // MARK: Sidebar

    private func itemID(_ text: String, in list: TabList) throws -> String {
        switch ShortIDs.match(text, in: list.itemIDs) {
        case .one(let id): return id
        case .ambiguous: throw ControlFailure("ambiguous_item", "more than one tab or folder starts with \(text), so pass more of its id")
        case .unknown: throw ControlFailure("unknown_item", "no tab or folder \(text) in the sidebar, so call tabs_list for the ids")
        }
    }

    private func folderID(_ text: String, in list: TabList) throws -> String {
        let id = try itemID(text, in: list)
        guard list.folder(id) != nil else { throw ControlFailure("unknown_item", "\(text) is a tab, not a folder") }
        return id
    }

    private func indexArg(_ args: [String: JSON]) -> Int? {
        args["index"]?.number.map { Int(min(max($0, 0), 10_000)) }
    }

    // A move with no where keeps the item's section, and one with no folder keeps its folder unless where says pinned.
    private func movePlace(_ args: [String: JSON], for id: String, in list: TabList) throws -> TabPlace {
        let parent = try args["folder"]?.string.map { try folderID($0, in: list) }
        let index = indexArg(args)
        let section = list.isFavorite(id) ? "favorites" : list.open.contains(where: { $0.id == id }) ? "open" : "pinned"
        switch args["where"]?.string ?? (parent != nil ? "pinned" : section) {
        case "favorites":
            guard parent == nil else { throw ControlFailure("bad_place", "a favorite can't go in a folder") }
            return .favorite(index ?? .max)
        case "pinned":
            let folder = parent ?? (args["where"] == nil ? list.parent(of: id) : nil)
            return .pinned(folder: folder, index: index ?? .max)
        case "open":
            guard parent == nil else { throw ControlFailure("bad_place", "an open tab can't go in a folder, so pin it there") }
            return .open(index ?? .max)
        default:
            throw ControlFailure("bad_place", "where must be favorites, pinned or open")
        }
    }

    // Every check runs on a copy first, so a change the list refuses writes nothing. The rows glide as a menu move does.
    private func changeSidebar(_ space: Space, _ body: (inout TabList) throws -> Void) throws {
        var copy = sidebarList(space)
        try body(&copy)
        guard let live = spaceTabs[space.id] else { return main.editSaved(space.id) { _ = try? body(&$0) } }
        if live === main.current, let rows = main.shell?.sidebar.list {
            rows.gliding(.move) { live.edit { _ = try? body(&$0) } }
        } else {
            live.edit { _ = try? body(&$0) }
        }
    }

    private func itemRow(_ id: String, in space: Space) -> JSON {
        let list = sidebarList(space)
        let short = JSON(ShortIDs.make(list.itemIDs)[id])
        if let index = list.favorites.firstIndex(where: { $0.id == id }) {
            return ["item": short, "name": JSON(list.favorites[index].rowTitle), "where": "favorites", "folder": .null, "index": JSON(index)]
        }
        if let index = list.open.firstIndex(where: { $0.id == id }) {
            return ["item": short, "name": JSON(list.open[index].rowTitle), "where": "open", "folder": .null, "index": JSON(index)]
        }
        let line = list.shelfLines(all: true).first { $0.id == id }
        let name = list.folder(id)?.name ?? list.tab(id)?.rowTitle
        return ["item": short, "name": JSON(name), "where": "pinned", "folder": JSON(line?.folder.flatMap { list.folder($0)?.name }),
                "index": JSON(line?.index ?? 0)]
    }

    private func removeLine(_ id: String, in list: TabList) -> (symbol: String, text: String) {
        if let folder = list.folder(id) { return ("folder", "Remove the folder \(folder.name) and keep its tabs") }
        let title = list.tab(id)?.rowTitle ?? ""
        if list.isFavorite(id) { return ("star.slash", "Remove the favorite \(title)") }
        if list.isPinned(id) { return ("pin.slash", "Remove the pinned tab \(title)") }
        return ("xmark.circle", "Close the open tab \(title)")
    }

    // The log keeps what Claude changed and how the user answered, never a URL, title or name.
    private func logEdit(_ event: String, space: String, items: Int, outcome: String, _ args: [String: JSON]) {
        agents.logEdit(["event": JSON(event), "space": JSON(space), "items": JSON(items), "outcome": JSON(outcome),
                        "run": JSON(args["run"]?.string)])
    }
}

@MainActor
private final class AskGate {
    var continuation: CheckedContinuation<Bool?, Never>?
    var timer: Task<Void, Never>?

    func finish(_ answer: Bool?) {
        timer?.cancel()
        continuation?.resume(returning: answer)
        continuation = nil
    }
}
