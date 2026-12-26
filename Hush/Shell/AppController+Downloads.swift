import AppKit
import HushCore

extension AppController {
    func downloaded(_ download: HushDownload) {
        let changed = download.isPrivate
            ? privateDownloads.update(id: download.id, path: download.path, state: download.state, received: download.received, total: download.total)
            : downloads.update(id: download.id, path: download.path, state: download.state, received: download.received, total: download.total)
        let shows = download.isPrivate ? privateWindows : [main]
        let list = download.isPrivate ? privateDownloads : downloads
        let toast = shows.last?.toast
        if changed {
            let name = (download.path as NSString).lastPathComponent
            Log.line("download \(download.state.rawValue): \(download.logName)")
            switch download.state {
            case .done: toast?.show("Downloaded \(name)", .downloaded)
            case .failed where download.blocked:
                toast?.show("macOS keeps Hush out of Downloads", .problem, action: "Open Settings", seconds: 8) { [testing] in
                    if testing { return Log.line("download: would open Files & Folders in System Settings") }
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
                }
            case .failed: toast?.show("\(name) failed to download", .problem)
            case .running, .cancelled: break
            }
            refreshSidebars()
        } else {
            for window in shows { window.shell?.sidebar.showDownloads(rows: list.rows, ring: list.ring) }
        }
    }

    func downloadAction(_ id: String, _ action: DownloadAction) {
        guard let download = (downloads.rows + privateDownloads.rows).first(where: { $0.id == id }) else { return }
        switch action {
        case .open: opener.open(download.path)
        case .reveal: opener.reveal(download.path)
        case .drag(let event, let row): opener.drag(download.path, from: row, event: event)
        case .cancel: if !engine.cancelDownload(id) { Log.line("a download had already stopped") }
        case .remove:
            downloads.remove(id)
            privateDownloads.remove(id)
            refreshSidebars()
        }
    }

    // A click on a banner brings Hush forward on what it's about. A chat opens in the panel beside its tab, and a task's
    // ask shows its page in the card, after opening the chat that started it so the panel says what Claude was doing.
    func openNote(_ target: NoteTarget) {
        switch target {
        case .chat(let name):
            guard runs.run(name) != nil else { return }
            if !testing { NSApp.activate() }
            main.openAnswer(name)
        case .task(let name):
            guard agents.listed(name) != nil else { return }
            if !testing { NSApp.activate() }
            main.showClaudePage(task: name)
        case .site:
            break
        case .edit:
            guard let ask = waitingAsk?.ask else { return }
            // The ask shows in the chat that asked, so the banner opens that chat, and the window comes forward with it.
            if let run = ask.run { main.openAnswer(run) }
            main.comeForward()
        }
    }

    // A click on a site's banner brings Hush forward on the tab that posted it, while a tab still shows that page.
    // A service worker's notification names no page, so its site picks the tab through wantsFront.
    func sitePicked(_ note: SiteNote, body: Bool) {
        sitePick = (note.home, ProcessInfo.processInfo.systemUptime)
        guard body else { return }
        let posted = note.page.map { CommandRows.page($0.absoluteString) }
        let front = main.current?.space.id
        let holders = spaceTabs.filter { $0.value.browser.profile === note.home }.sorted { a, b in a.key == front && b.key != front }
        let home = posted.flatMap { address in
            holders.lazy.compactMap { entry in
                entry.value.pages.first { $0.value.url.map { CommandRows.page($0.absoluteString) } == address }.map { (entry.key, $0.key) }
            }.first
        }
        Task {
            if let (space, tab) = home { await main.showTab(tab, in: space) }
            bringForward()
        }
    }

    func sitePickOpen(for tabs: SpaceTabs) -> Bool {
        guard let sitePick else { return false }
        return sitePick.profile === tabs.browser.profile && ProcessInfo.processInfo.systemUptime - sitePick.at < 2
    }

    func wantsFront(_ page: HushPage, in tabs: SpaceTabs) {
        guard let tab = tabs.id(of: page) else { return }
        guard sitePickOpen(for: tabs) else { return Log.line("a page asked to come forward with no banner pick, so it stays where it is") }
        Task {
            await main.showTab(tab, in: tabs.space.id)
            bringForward()
        }
    }

    func bringForward() {
        guard !testing else { return }
        showMainWindow(nil)
        NSApp.activate()
    }
}
