import AppKit
import HushCore

// A protocol method missing here is a BrowserWindow method with the same signature, so it needs no forwarder.
extension BrowserWindow: SidebarActions {
    func selectTab(_ id: String) { app.main.pick(id) }
    func closeFromList(_ id: String) { app.main.closeAfterEvent(id) }
    func toggleFolder(_ id: String) { current?.toggleFolder(id) }
    func clearFolderIcon(_ id: String) { app.main.setFolderIcon(id, nil) }
    func clearSpaceIcon(_ id: String) { app.setSpaceIcon(id, nil) }
    func copyFolderLinks(_ id: String) { app.copyLinks(tabs: current?.list.folder(id)?.tabs.map(\.id) ?? []) }
    func chatWithFolder(_ id: String) { app.addToChat(tabs: current?.list.folder(id)?.tabs.map(\.id) ?? []) }
    func moveToFolder(_ id: String, into folder: String) { current?.moveToFolder(id, folder) }
    func openNewTab() { app.newTab(nil) }
    func togglePin(_ id: String) { current?.togglePin(id) }
    func separateTab(_ id: String) { current?.separate(id) }
    func dissolve(_ id: String) { current?.dissolve(id) }
    func setHome(_ id: String) { app.main.withOwner(of: id) { $0.setHome(id) } }
    func toggleDownloadsPanel() { app.toggleDownloads(nil) }
    func sweepOpenTabs() { app.main.clearOpen(swept: true) }
    func moveFolder(_ id: String, toSpace space: String) { Task { await moveFolder(id, to: space) } }

    func openSpace(_ id: String) {
        guard let space = spaces.find(id) else { return }
        Task { await app.activate(space) }
    }

    func askAbout(tabs ids: [String]) {
        shell?.sidebar.list.dropPicks()
        app.addToChat(tabs: ids)
    }

    func moveSelection(_ ids: [String], toSpace space: String) {
        shell?.sidebar.list.dropPicks()
        Task { await app.main.moveTabs(ids, to: space) }
    }

    func moveTab(_ id: String, toSpace space: String) {
        if app.favoriteHome(id) != nil {
            app.main.withOwner(of: id) { [weak self] in self?.moveFavorite(id, from: $0, toSpace: space) }
        } else {
            Task { await moveTab(id, to: space) }
        }
    }
}

extension BrowserWindow {
    func askDeleteSpace(_ id: String) { app.askDeleteSpace(id) }
    func askNewSpace() { app.askNewSpace() }
    func askSpaceIcon(_ id: String) { app.askSpaceIcon(id) }
    func askSpaceName(_ id: String) { app.askSpaceName(id) }
    func askSpaceSites(_ id: String) { app.askSpaceSites(id) }
    func claudeRowMenu(_ id: String) -> NSMenu? { app.claudeRowMenu(id) }
    func copyLink(tab id: String) { app.copyLink(tab: id) }
    func copyLinks(tabs ids: [String]) { app.copyLinks(tabs: ids) }
    func downloadAction(_ id: String, _ action: DownloadAction) { app.downloadAction(id, action) }
    func fingers(_ event: SpaceSwipe.Event, fresh: Bool) { app.fingers(event, fresh: fresh) }
    func media(_ command: MediaCommand) { app.media(command) }
    func moveSpace(_ id: String, to place: Int) { app.moveSpace(id, to: place) }
    func newTab(inFolder id: String) { app.newTab(inFolder: id) }
    func setSpaceColor(_ id: String, _ hex: String) { app.setSpaceColor(id, hex) }
    func stepSpace(by step: Int) { app.stepSpace(by: step) }
    func tabList(of space: String) -> TabList? { app.tabList(of: space) }
    func toggleClaudePage(_ id: String) { app.toggleClaudePage(id) }
    var favoriteTiles: [(id: String, home: Space)] { app.favoriteTiles }
    var front: (tabs: SpaceTabs, id: String)? { app.front }
}
