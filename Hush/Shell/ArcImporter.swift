import AppKit
import HushCore

@MainActor
protocol ArcImportHost: AnyObject {
    var spaces: Spaces! { get }
    var sites: SiteLog! { get }
    var toast: Toast? { get }
    var askFree: Bool { get }
    var quitting: Bool { get }
    var spaceTabs: [String: SpaceTabs] { get }
    var tabsFile: TabsFile { get set }
    func showAsk(_ ask: Ask, reply: @escaping (String?) -> Void)
    func makeSpace(_ text: String, color: String, from source: Space?, pinned: Bool) async throws -> Space
    func refreshSidebar()
    func scheduleSave()
    func share(_ list: TabList, of space: String)
}

@MainActor
final class ArcImporter {
    private unowned let host: ArcImportHost
    private let testDir: URL?
    private let historyHold: TimeInterval
    private var copying = false
    private var stopping = false
    private var afterCopy: (() -> Void)?
    private var held: CheckedContinuation<Void, Never>?

    init(host: ArcImportHost, testDir: URL?, historyHold: TimeInterval) {
        self.host = host
        self.testDir = testDir
        self.historyHold = historyHold
    }

    // A quit between a batch's store and its mark would copy that batch again at the next import, so the copy ends its batch first.
    func holdsQuit(then resume: @escaping () -> Void) -> Bool {
        guard afterCopy == nil else { return true }
        guard copying, !stopping else { return false }
        stopping = true
        Log.line("quit: the Arc history copy ends its batch first")
        afterCopy = resume
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.copyEnded() }
        releaseBatch()
        return true
    }

    private var arcFolder: URL {
        // A test instance must never read the user's own Arc data, so it looks for Arc in its own folder.
        testDir?.appending(path: "Arc") ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Arc")
    }

    func start() {
        guard host.askFree else { return NSSound.beep() }
        guard let data = try? Data(contentsOf: arcFolder.appending(path: "StorableSidebar.json")) else {
            Log.line("arc import: no sidebar file")
            host.toast?.show("Arc's sidebar isn't on this Mac", .problem)
            return
        }
        guard let plan = try? FromArc.Sidebar.parse(data).plan(into: host.spaces.list) else {
            Log.line("arc import: the sidebar file is unreadable")
            host.toast?.show("Hush can't read Arc's sidebar", .problem)
            return
        }
        guard !plan.steps.isEmpty else {
            host.toast?.show("Arc has no pinned tabs to import", .note)
            return
        }
        host.showAsk(Ask(title: "Import from Arc?", message: summary(plan), confirm: "Import")) { [weak self] text in
            guard text != nil else { return Log.line("arc import: canceled") }
            Task { await self?.run(plan) }
        }
    }

    private func summary(_ plan: FromArc.Plan) -> String {
        var lines = ["Arc's pinned tabs, folders and favorites go after each Space's own, and tabs a Space already pins stay out.", ""]
        for step in plan.steps {
            let shares: String? = switch step.profileFrom {
            case .existing(let id): host.spaces.find(id)?.name
            case .new(let name): name
            case nil: nil
            }
            let into = switch step.target {
            case .existing(let id): host.spaces.find(id)?.name ?? step.arcName
            case .new: shares.map { "a new Space on \($0)'s profile" } ?? "a new Space"
            }
            let history = step.history && FileManager.default.fileExists(atPath: historyFile(step.profile).path) ? " and its history" : ""
            lines.append("\(step.arcName): \(step.tabCount) \(step.tabCount == 1 ? "tab" : "tabs")\(history) into \(into)")
        }
        if !plan.leftOut.isEmpty {
            lines += ["", "Left out, since Hush holds \(SpaceStore.limit) Spaces: \(plan.leftOut.joined(separator: ", "))"]
        }
        if let staying = plan.staying.line { lines += ["", staying] }
        return lines.joined(separator: "\n")
    }

    // Arc's Spaces on one Arc profile share one Hush profile, so a new Space joins the profile of the Space its Arc profile went to first.
    private func run(_ plan: FromArc.Plan) async {
        var made: [String: Space] = [:]
        var into = Set<String>()
        var arrived: [(space: Space, profile: String, tabs: [Tab])] = []
        var history: [(space: Space, profile: String)] = []
        for step in plan.steps {
            let space: Space
            switch step.target {
            case .existing(let id):
                guard let found = host.spaces.find(id) else { continue }
                space = found
            case .new(let name):
                if let earlier = made[name.lowercased()] {
                    space = earlier
                } else {
                    let anchor: Space? = switch step.profileFrom {
                    case .existing(let id): host.spaces.find(id)
                    case .new(let other): made[other.lowercased()]
                    case nil: nil
                    }
                    guard let fresh = try? await host.makeSpace(name, color: SpaceColor.unused(in: host.spaces.list), from: anchor, pinned: false) else {
                        Log.line("arc import: couldn't make a Space for \(name)")
                        continue
                    }
                    made[name.lowercased()] = fresh
                    space = fresh
                }
            }
            let fresh: [Tab]
            if let tabs = host.spaceTabs[space.id] {
                fresh = tabs.importTabs(step.items, favorites: step.favorites)
            } else {
                var list = host.tabsFile.spaces[space.id] ?? TabList()
                let before = Set(list.pinned.map(\.id))
                list.adopt(step.items, favorites: step.favorites)
                fresh = list.pinned.filter { !before.contains($0.id) }
                if !fresh.isEmpty {
                    host.tabsFile.spaces[space.id] = list
                    host.share(list, of: space.id)
                }
            }
            if step.history { history.append((space, step.profile)) }
            guard !fresh.isEmpty else { continue }
            into.insert(space.id)
            arrived.append((space, step.profile, fresh))
        }
        let added = arrived.map(\.tabs.count).reduce(0, +)
        Log.line("arc import: \(added) tabs into \(into.count) Spaces, \(made.count) of them new")
        if !made.isEmpty { MainMenu.refreshSpaces(host.spaces.list) }
        if added > 0 {
            host.refreshSidebar()
            host.scheduleSave()
        }
        Task {
            if !arrived.isEmpty { await copyIcons(arrived) }
            await copyHistory(history)
        }
        let tabs = added == 1 ? "tab" : "tabs", spacesWord = into.count == 1 ? "Space" : "Spaces"
        host.toast?.show(added == 0 ? "Arc's tabs are already in Hush" : "Imported \(added) \(tabs) from Arc into \(into.count) \(spacesWord)", added == 0 ? .note : .done)
    }

    private func historyFile(_ profile: String) -> URL { arcFolder.appending(path: "User Data/\(profile)/History") }

    // Arc keeps years of visits, so they copy in batches and each stored batch moves the mark the next import resumes from.
    private func copyHistory(_ targets: [(space: Space, profile: String)]) async {
        // The icons copy first and the quit waits only for a history copy, so one that comes after the quit never starts.
        guard !host.quitting else { return }
        // Two imports reading one mark would copy the same visits twice, and the running one catches up anyway.
        guard !copying else { return Log.line("arc history: a copy is already running") }
        copying = true
        defer {
            copying = false
            copyEnded()
        }
        var copied = 0, into = 0, batches = 0, stalled = false
        for (space, profile) in targets where !stopping && !host.quitting && !stalled {
            let file = historyFile(profile)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            let target: HushProfile
            do { target = try await host.spaces.profile(for: space) } catch {
                Log.line("arc history: \(space.name)'s profile didn't load: \(error)")
                continue
            }
            var here = 0
            while !stopping && !host.quitting {
                let after = host.spaces.arcHistoryMark(folder: target.folder, arcProfile: profile)
                let batch: [FromArc.History.Visit]
                do { batch = try await Task.detached { try FromArc.History.read(file, after: after, limit: 2000) }.value } catch {
                    Log.line("arc history: unreadable History for \(profile): \(error)")
                    break
                }
                guard let last = batch.last else { break }
                let visits = batch.compactMap { visit in
                    URL(string: visit.url).map { HistoryVisit(url: $0, title: visit.title, time: visit.time, transition: visit.transition) }
                }
                if !visits.isEmpty, await !target.addVisits(visits) {
                    Log.line("arc history: \(space.name)'s profile turned down \(visits.count) visits")
                    break
                }
                if batches > 0, historyHold > 0, !stopping { await holdBatch(historyHold) }
                // The engine answers an add once it is queued, and a quit with a large queue can end before any of it is stored, so the mark moves only once the batch is stored.
                guard await target.historyStored() else {
                    stalled = true
                    break
                }
                host.spaces.setArcHistoryMark(folder: target.folder, arcProfile: profile, to: last.id)
                here += visits.count
                batches += 1
            }
            copied += here
            if here > 0 {
                into += 1
                host.sites.fill(host.spaces.spaces(on: target.folder).map(\.id), from: target, again: true)
            }
            if stalled { Log.line("arc history: \(space.name)'s profile didn't store a batch, so the copy stopped after \(copied) visits") }
        }
        if !stalled { Log.line("arc history: \(copied) visits into \(into) Spaces") }
        if copied > 0 { host.toast?.show("Copied \(copied.formatted()) \(copied == 1 ? "visit" : "visits") from Arc's history", .done) }
    }

    // A quit ends the hold, so the batch it held still lands and the quit never waits out the hold.
    private func holdBatch(_ hold: TimeInterval) async {
        Log.line("arc history: holds a batch \(hold) s with its visits added")
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            held = done
            DispatchQueue.main.asyncAfter(deadline: .now() + hold) { [weak self] in self?.releaseBatch() }
        }
    }

    func releaseBatch() {
        let waiting = held
        held = nil
        waiting?.resume()
    }

    func copyEnded() {
        let next = afterCopy
        afterCopy = nil
        next?()
    }

    // Hush's profiles have never seen the imported sites, so each new tab takes the icon Arc keeps for it.
    private func copyIcons(_ arrived: [(space: Space, profile: String, tabs: [Tab])]) async {
        var copied = 0, stopped = false
        for (space, profile, tabs) in arrived {
            let icons: [String: FromArc.Icons.Icon]
            let file = arcFolder.appending(path: "User Data/\(profile)/Favicons"), pages = tabs.map(\.url)
            // Arc's Favicons file holds years of icons, so the read runs off main as the history's does.
            do {
                icons = try await Task.detached { try FromArc.Icons.read(file, pages: pages) }.value
            } catch {
                Log.line("arc icons: unreadable Favicons for \(profile): \(error)")
                continue
            }
            guard !icons.isEmpty else { continue }
            // A read can end after the quit began, and a profile loaded or an icon written then lands in the engine's teardown, so the stage stops there.
            guard !host.quitting else { stopped = true; break }
            let target: HushProfile
            do { target = try await host.spaces.profile(for: space) } catch {
                Log.line("arc icons: \(space.name)'s profile didn't load: \(error)")
                continue
            }
            var written: [String] = []
            for tab in tabs {
                guard !host.quitting else { break }
                guard let icon = icons[tab.url], let page = URL(string: tab.url) else { continue }
                if await target.setFavicon(icon.png, for: page) { written.append(tab.id) }
            }
            copied += written.count
            // The pages close once the quit began, so a refetch then would only ask pages that are going.
            guard !host.quitting else { stopped = true; break }
            host.spaceTabs[space.id]?.refetchIcons(written)
        }
        let total = arrived.map(\.tabs.count).reduce(0, +)
        Log.line(stopped ? "arc icons: the quit stopped the copy at \(copied) of \(total) tabs" : "arc icons: \(copied) of \(total) tabs")
    }
}
