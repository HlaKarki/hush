import AppKit
import HushCore

// A protocol method missing here is a BrowserWindow method with the same signature, so it needs no forwarder.
extension BrowserWindow: SidebarActions {
    func selectTab(_ id: String) { pick(id) }
    func closeFromList(_ id: String) { closeAfterEvent(id) }
    func toggleFolder(_ id: String) { current?.toggleFolder(id) }
    func clearFolderIcon(_ id: String) { setFolderIcon(id, nil) }
    func clearSpaceIcon(_ id: String) { app.setSpaceIcon(id, nil) }
    func copyFolderLinks(_ id: String) { copyLinks(tabs: current?.list.folder(id)?.tabs.map(\.id) ?? []) }
    func chatWithFolder(_ id: String) { app.addToChat(tabs: current?.list.folder(id)?.tabs.map(\.id) ?? []) }
    func moveToFolder(_ id: String, into folder: String) { current?.moveToFolder(id, folder) }
    func openNewTab() { app.newTab(nil) }
    func togglePin(_ id: String) { current?.togglePin(id) }
    func separateTab(_ id: String) { current?.separate(id) }
    func dissolve(_ id: String) { current?.dissolve(id) }
    func setHome(_ id: String) { withOwner(of: id) { $0.setHome(id) } }
    func toggleDownloadsPanel() { app.toggleDownloads(nil) }
    func sweepOpenTabs() { clearOpen(swept: true) }
    func moveFolder(_ id: String, toSpace space: String) { Task { await moveFolder(id, to: space) } }

    func openSpace(_ id: String) {
        guard let space = spaces.find(id) else { return }
        Task { await activate(space) }
    }

    func askAbout(tabs ids: [String]) {
        shell?.sidebar.list.dropPicks()
        app.addToChat(tabs: ids)
    }

    func moveSelection(_ ids: [String], toSpace space: String) {
        shell?.sidebar.list.dropPicks()
        Task { await moveTabs(ids, to: space) }
    }

    func moveTab(_ id: String, toSpace space: String) {
        if favoriteHome(id) != nil {
            withOwner(of: id) { [weak self] in self?.moveFavorite(id, from: $0, toSpace: space) }
        } else {
            Task { await moveTab(id, to: space) }
        }
    }
}

extension BrowserWindow {
    func claudeRowMenu(_ id: String) -> NSMenu? { app.claudeRowMenu(id) }
    func downloadAction(_ id: String, _ action: DownloadAction) { app.downloadAction(id, action) }
    func toggleClaudePage(_ id: String) { app.toggleClaudePage(id) }
}
