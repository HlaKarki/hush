import AppKit
import HushCore

extension BrowserWindow {
    var pageHost: NSView? { stage?.pageHost }

    // The task page in the card, and what the toolbar reads while it shows.
    var claudeShownPage: HushPage? { claudeTask.flatMap(agents.listed)?.window.shown }

    var displayPage: HushPage? { claudeShownPage ?? page }

    var recordingView: RecordingView? { recordingLater?.made }

    var answerCard: AnswerCard? { cardLater?.made }

    var findBar: FindBar? { findLater?.made }

    var emptyCard: EmptyCard? { emptyLater?.made }

    var linkPeekView: LinkPeekView? { peekLater?.made }

    // The tab in the card and the Space that holds it.
    var front: (tabs: SpaceTabs, id: String)? {
        if let guest { return guest }
        guard let current, let id = current.list.active else { return nil }
        return (current, id)
    }

    var shownBrowser: HushBrowser? { (guest?.tabs ?? current)?.browser }

    // Extensions and the engine's own asks go by the browser the engine calls focused, so that is the shown Space's while the main window is key.
    func settleFront() {
        frontLater?.cancel()
        frontLater = nil
        guard let window else { return }
        let shown = shownBrowser
        let keyShown = app.browser?.shownBrowser
        for tabs in spaceTabs.values {
            tabs.browser.follow(window.frame)
            if tabs.browser !== shown, tabs.browser !== keyShown { tabs.browser.isFront = false }
        }
        if window.isKeyWindow { shown?.isFront = true } else if shown !== keyShown { shown?.isFront = false }
    }

    // The Space the engine calls focused, which follows the shown one a moment later.
    var engineFront: String? { spaceTabs.first { $0.value.browser.isFront }?.key }

    // The engine's work on a focus change holds the main thread 3 to 5 ms, so a newly shown Space takes the focus once its page has drawn.
    func settleFrontSoon() {
        frontLater?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settleFront() }
        frontLater = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    // A Space this window hasn't opened yet reads its saved list, which a private window takes from the main window.
    func tabList(of space: String) -> TabList? { spaceTabs[space]?.list ?? savedList(of: space) }

    var listShown: TabList? { previewSpace.flatMap { tabList(of: $0.id) } ?? current?.list }

    // Every Space's favorites in the window's one order, each with the Space that holds it.
    var favoriteTiles: [(id: String, home: Space)] {
        var homes: [String: Space] = [:]
        let bySpace = spaces.list.map { space -> [String] in
            let ids = tabList(of: space.id)?.favorites.map(\.id) ?? []
            for id in ids where homes[id] == nil { homes[id] = space }
            return ids
        }
        return WindowFavorites.arranged(bySpace: bySpace, saved: favoriteOrder).compactMap { id in homes[id].map { (id, $0) } }
    }

    func favoriteHome(_ id: String) -> Space? {
        spaces.list.first { tabList(of: $0.id)?.isFavorite(id) == true }
    }

    func tabsChanged(_ tabs: SpaceTabs, _ change: SpaceTabs.Change) {
        if tabs.takeShelfEdit() { app.shareShelf(tabs.space.id, list: tabs.list.shared, from: self) }
        let save = change != .redraw
        // Only a favorite shows outside its own Space, so one that stops being a favorite gives the card back.
        if let guest, guest.tabs === tabs, !tabs.list.isFavorite(guest.id) { showTab(current?.list.active) }
        if tabs === current {
            // A launch or an Arc import brings hundreds of icons at once, and a page rewrites its title often, so only the user's own moves redraw at once.
            if change == .save { refreshSidebar() } else { refreshSidebarSoon() }
            // Closing or pinning a tab's opener changes whether Back can leave it.
            updateNavButtons()
            if save { syncPanesSoon() }
        } else if shownReads(tabs.space.id, favorites: !tabs.list.favorites.isEmpty) {
            refreshSidebarSoon()
            if tabs === guest?.tabs { updateNavButtons() }
        }
        if save {
            scheduleSave()
            armArchive()
        }
    }

    // The shown sidebar reads another Space only through its favorite tiles, including one that is leaving, and through the swipe's preview.
    func shownReads(_ space: String, favorites: Bool) -> Bool {
        favorites || shownTileHomes.contains(space) || previewSpace?.id == space
    }

    func refreshSidebarSoon() {
        guard !sidebarRefreshQueued else { return }
        sidebarRefreshQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.sidebarRefreshQueued = false
            self.refreshSidebar()
        }
    }

    func refreshSidebar() {
        guard let current, let sidebar = shell?.sidebar else { return }
        let forward = pagingForward
        pagingForward = nil
        let picture = forward == nil ? nil : sidebar.pictureList()
        // A favorite made later goes after the tiles already on screen, so the order shown is the one kept.
        let shown = favoriteTiles
        shownTileHomes = Set(shown.map(\.home.id))
        if !isPrivate { app.session.keepFavorites(shown.map(\.id)) }
        sidebarBuilder.refreshMedia()
        sidebar.update(sidebarBuilder.model(for: current.space), list: previewSpace.map(sidebarBuilder.model(for:)))
        if let forward { sidebar.enterList(forward: forward, leaving: picture) }
        if emptyCard?.isHidden == false { showEmptyNote() }
        // A chat redraws its whole transcript, so only the empty state follows a title change from here.
        // A chat's text stays as it is through a sidebar change, while its chips follow a closed or renamed tab.
        if answerCard?.run == nil { refreshPanel() } else if shell?.panelShown == true, panelKey == shownPanelKey {
            answerCard?.chipRow.show(chatChips())
        }
        sidebarBuilder.rowTitles.sweep()
    }

    func media(_ command: MediaCommand) {
        guard let shown = sidebarBuilder.shown, let page = spaceTabs[shown.space]?.pages[shown.tab] else { return }
        switch command {
        case .show: Task { await showTab(shown.tab, in: shown.space) }
        case .control(let control): page.controlMedia(control)
        }
    }

    // The read-only address over Claude's page shows that page's URL, so Return there must not load it into the tab underneath.
    @objc func addressEntered(_ sender: NSTextField) {
        guard sender.isEditable, let url = AddressInput.resolve(sender.stringValue), current != nil else { return }
        if page == nil {
            Task { await openURL(url) }
        } else {
            page?.load(url)
            focusPage()
        }
    }

    @objc func printPage(_ sender: Any?) {
        guard let page = app.little?.page ?? page, page.webDialog == nil else { return }
        page.printPage()
    }

    @objc func savePage(_ sender: Any?) {
        guard let page, page.webDialog == nil else { return }
        page.savePage()
    }

    @objc func copyURL(_ sender: Any?) {
        let little = app.little
        if little == nil, let picked = shell?.sidebar.list.selection, !picked.isEmpty { return copyLinks(tabs: picked) }
        guard let url = (little?.page ?? displayPage)?.url?.absoluteString else { return NSSound.beep() }
        copy(url: url, in: little)
    }

    func copyLink(tab id: String) {
        guard let url = current?.list.tab(id)?.url ?? favoriteHome(id).flatMap({ tabList(of: $0.id)?.tab(id)?.url }) else { return }
        copy(url: url)
    }

    func copyLinks(tabs ids: [String]) {
        let urls = ids.compactMap { current?.list.tab($0)?.url }.map(CleanLink.clean)
        guard !urls.isEmpty else { return }
        copy(urls.joined(separator: "\n"), toast: urls.count == 1 ? "Copied 1 link" : "Copied \(urls.count) links")
    }

    @objc func copyMarkdownURL(_ sender: Any?) {
        let little = app.little
        guard let page = little?.page ?? displayPage, let url = page.url?.absoluteString else { return NSSound.beep() }
        copy(MarkdownLink.text(title: page.title, url: CleanLink.clean(url)), toast: "Copied URL as Markdown", in: little)
    }

    func copy(url: String, in little: LittleWindow? = nil) {
        copy(CleanLink.clean(url), toast: "Copied URL", isURL: true, in: little)
    }

    // The main window may sit behind a Little window or on another screen, so a Little window's copy shows its own toast.
    func copy(_ text: String, toast message: String, isURL: Bool = false, in little: LittleWindow? = nil) {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if isURL { item.setString(text, forType: .URL) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
        (little?.toast ?? toast)?.show(message, .copied)
    }

    @objc func zoomIn(_ sender: Any?) { zoom(by: ZoomSteps.next(after:)) }

    @objc func zoomOut(_ sender: Any?) { zoom(by: ZoomSteps.previous(before:)) }

    @objc func actualSize(_ sender: Any?) {
        page?.resetZoom()
        showZoom()
    }

    func zoom(by step: (Double) -> Double?) {
        guard let page, let factor = step(page.zoom) else { return NSSound.beep() }
        page.setZoom(factor)
        showZoom()
    }

    func showZoom() {
        shell?.toolbar.showZoom(page.flatMap { $0.screen == nil ? ZoomSteps.percent($0.zoom) : nil })
    }

    func openURL(_ url: URL) async -> NSWindow? {
        guard let from = current?.space.id else { return nil }
        let target = LinkRouter.space(for: url, in: spaces.list, current: from)
        if target != from, let space = spaces.find(target) { await activate(space, startTab: false) }
        guard let tabs = current, tabs.space.id == target else {
            // A Space deleted during its load can't take the link, so the link goes where it would with that Space gone.
            if !spaces.list.contains(where: { $0.id == target }) { return await openURL(url) }
            app.switchLost(to: target, "a link for \(target) was dropped because that Space didn't load")
            return nil
        }
        // A Space switch already pages the list in, so only a tab in the Space the user is in drops in.
        showTab(target == from ? dropIn(url, in: tabs) : tabs.openTab(url))
        return window
    }

    // Like Arc, the field shows the site until the user edits it, then the whole URL with all of it selected.
    func restoreAddress() {
        let shown = displayPage?.address.map(AddressInput.display) ?? ""
        addressField?.stringValue = shown
        syncedAddress = shown
        shell?.toolbar.showTitle(displayPage.flatMap { shown in shown.address.flatMap { AddressInput.title(shown.title, for: $0) } })
    }

    // Claude's page keeps the field read only, so a click there selects the whole URL for a copy and typing changes nothing.
    func editAddress() {
        guard let field = addressField, let url = displayPage?.address, field.stringValue == syncedAddress else { return }
        field.stringValue = AddressInput.full(url)
        syncedAddress = field.stringValue
        DispatchQueue.main.async { field.currentEditor()?.selectAll(nil) }
    }

    func focusPage() {
        if appAsk?.focus() == true || openDialog?.focus() == true { return }
        // The engine can answer a close after the user opened the command bar, so the tab it shows next leaves the bar its keys.
        if commandBar?.isHidden == false { return }
        guard let host = stage?.focusHost, let target = window?.focusPage(in: host), claudeTask == nil, !(target is ClaudeShield),
              page?.hasFocus != true else { return }
        Log.line("the page didn't take the focus, responder \(type(of: target))")
    }

    func pageChanged(_ changed: HushPage) {
        for wait in loadWaits where wait.page === changed && changed.commits > wait.past && !changed.isLoading {
            settle(wait, true)
        }
        if changed === claudeShownPage {
            refreshClaudePage()
            refreshClaudeChrome()
        }
        // Playwright treats a crashed page as gone for good, so the lend ends and the user lends the tab again after a reload.
        if changed.crash != nil, let lend = agents.lends.lend(for: changed) { agents.lends.unlend(lend.name, reason: .crashed) }
        stage?.refresh(changed)
        toast?.settle()
        // Zap and Capture belong to one site on a page that answers, so a move to another site, a crash or a hang ends them.
        if let zap, changed === zap.page,
           changed.crash != nil || changed.isHung || changed.url?.host().flatMap(ZapList.site) != zap.site { endZap() }
        if let capture, changed === capture.page,
           changed.crash != nil || changed.isHung || changed.url?.host().flatMap(ZapList.site) != capture.site { endCapture() }
        if let boosting, changed === boostPage, changed.url?.host().flatMap(ZapList.site) != boosting { endBoost() }
        // Every page in every Space lands here, so the sidebar redraws only when the media bar would change.
        if sidebarBuilder.mediaRow() != sidebarBuilder.shown { refreshSidebar() }
        guard changed === page else { return }
        showZoom()
        shell?.toolbar.showInsecure(changed.security == .insecure)
        app.showStoreOffer()
        showDevBar()
        // Focus alone doesn't block the update, only text the user typed and hasn't sent yet.
        if let field = addressField, let url = changed.address,
           field.currentEditor() == nil || field.stringValue == syncedAddress {
            let shown = field.currentEditor() == nil ? AddressInput.display(url) : AddressInput.full(url)
            field.stringValue = shown
            syncedAddress = shown
        }
        shell?.toolbar.showTitle(changed.address.flatMap { AddressInput.title(changed.title, for: $0) })
        window?.title = windowTitle(changed.title)
        updateNavButtons()
        // A cross-process navigation swaps the engine's view and AppKit drops focus to the window, so put it back.
        if let win = window, win.firstResponder === win { focusPage() }
    }

    // The new button reaches the toolbar a moment after the add, so the note waits for it.
    func noteExtension(_ id: String, _ name: String) {
        pendingNote = (id, name, ProcessInfo.processInfo.systemUptime)
        showPendingNote()
    }

    private func showPendingNote() {
        guard let wanted = pendingNote, let shell else { return }
        guard ProcessInfo.processInfo.systemUptime - wanted.at < 5 else { return pendingNote = nil }
        let bar = shell.toolbar.extensionBar
        guard let button = bar.buttons[wanted.id], !button.isHidden else { return }
        shell.layoutSubtreeIfNeeded()
        pendingNote = nil
        extensionNoteLater?.view.show("\(wanted.name) is in your toolbar", under: button, in: shell)
    }

    func refreshExtensions() {
        let actions = shownBrowser?.actions ?? []
        shell?.toolbar.showExtensions(actions)
        extensionListLater?.made?.update(actions, off: shownBrowser?.offHere ?? [])
        if !isPrivate { app.showStoreOffer() }
        showPendingNote()
        if let shown = extensionPopups?.shown, !actions.contains(where: { $0.id == shown.popup.id }) {
            extensionPopups?.close("extension removed")
        }
    }

    @objc func manageExtensions(_ sender: Any?) { openInNewTab(HushEngine.extensionsPage) }

    @objc func showHistory(_ sender: Any?) { openInNewTab(HushEngine.historyPage) }

    @objc func showWhatsNew(_ sender: Any?) { openInNewTab(HushEngine.changelogPage) }

    @objc func deleteBrowsingData(_ sender: Any?) {
        guard let space = current?.space else { return NSSound.beep() }
        let form = DeleteDataForm(spaces: [space.name] + spaces.sharing(space.id).map(\.name))
        var ask = Ask(title: "Delete Browsing Data", message: "Site permissions and extensions stay. This can't be undone.",
                      confirm: "Delete Data", destructive: true, form: form)
        ask.ready = { [weak form] in form?.pick.isEmpty == false }
        form.onChange = { [weak self] in self?.appAsk?.refresh() }
        showAsk(ask) { [weak self] text in
            guard text != nil else { return }
            Task { await self?.deleteData(form.pick, in: space) }
        }
    }

    func deleteData(_ pick: DataDelete, in space: Space) async {
        guard let said = pick.toast else { return }
        guard let profile = try? await spaces.profile(for: space) else {
            toast?.show("Couldn't open \(space.name)'s profile", .problem)
            return
        }
        guard await profile.deleteData(pick) else {
            toast?.show("Couldn't delete the saved history", .problem)
            return
        }
        toast?.show(said, .removed)
    }

    func openInNewTab(_ address: String) {
        guard let current, let url = URL(string: address) else { return }
        showTab(dropIn(url, in: current))
    }

    // A new tab drops into the list the way a background link's row does, while its page shows at once.
    func dropIn(_ url: URL, in tabs: SpaceTabs) -> String {
        guard tabs === current, let shell, shell.sidebarShown || shell.sidebarPeeking else { return tabs.openTab(url) }
        var id = ""
        shell.sidebar.list.gliding(.open) { id = tabs.openTab(url) }
        return id
    }

    // The toolbar reads Claude's page while the card shows it: its address, its Back and Forward, its load, and no
    // developer bar. Leaving puts the tab's own address and buttons back.
    func refreshClaudeChrome() {
        guard let shown = claudeShownPage else {
            addressField?.isEditable = true
            if addressField?.currentEditor() == nil { restoreAddress() }
            shell?.toolbar.showInsecure(page?.security == .insecure)
            showZoom()
            app.showStoreOffer()
            window?.title = windowTitle(page?.title)
            updateNavButtons()
            showDevBar()
            return
        }
        addressField?.isEditable = false
        let selected = addressField?.currentEditor() != nil
        let drawn = shown.address.map(selected ? AddressInput.full : AddressInput.display) ?? ""
        if !selected || addressField?.stringValue != drawn {
            addressField?.stringValue = drawn
            syncedAddress = drawn
        }
        shell?.toolbar.showTitle(shown.address.flatMap { AddressInput.title(shown.title, for: $0) })
        shell?.toolbar.showInsecure(shown.security == .insecure)
        window?.title = windowTitle(shown.title)
        updateNavButtons()
        showDevBar()
    }

    func updateNavButtons() {
        guard let toolbar = shell?.toolbar else { return }
        let shown = displayPage
        toolbar.back.isEnabled = claudeShownPage.map(\.canGoBack) ?? canGoBack
        toolbar.forward.isEnabled = shown?.canGoForward ?? false
        toolbar.reload.isEnabled = shown != nil
        toolbar.showStop(shown?.isLoading == true)
        toolbar.loadGlow.show(loading: shown?.isLoading == true, progress: shown?.loadProgress ?? 0, page: shown.map(ObjectIdentifier.init))
    }

    @objc func openLocation(_ sender: Any?) {
        if let little = app.little { return little.focusField() }
        endPeek()
        extensionPopups?.close("address")
        fullScreen?.end()
        guard let field = addressField else { return }
        window?.makeFirstResponder(field)
    }

    @objc func newTab(_ sender: Any?) {
        if let bar = commandBar, !bar.isHidden { return closeCommandBar(keep: true) }
        app.leaveLittle()
        endPeek()
        extensionPopups?.close("new tab")
        openCommandBar()
        guard let kept = keptBar, commandBar?.isHidden == false else { return }
        keptBar = nil
        commandBar?.restore(kept)
    }

    func newTab(inFolder id: String) {
        guard let folder = current?.list.folder(id) else { return }
        openBar(for: .folder(id), placeholder: "New Tab in \(folder.name)")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        fill(menu, "Recently Closed", current?.recentlyClosed(AppController.recentlyClosedRows) ?? []) { [weak self] in self?.reopen($0) }
        fill(menu, "Archived Tabs", current?.archived(AppController.archivedRows) ?? []) { [weak self] in self?.unarchive($0) }
    }

    // AppKit asks again on every Cmd key while the command bar holds the items it listed, so the items change only with the list.
    func fill(_ menu: NSMenu, _ title: String, _ tabs: [Tab], pick: @escaping (String) -> Void) {
        guard let holder = menu.item(withTitle: title), let list = holder.submenu else { return }
        holder.isHidden = tabs.isEmpty
        guard tabs.map(\.id) != list.items.compactMap({ $0.representedObject as? String }) else { return }
        list.removeAllItems()
        for tab in tabs {
            let row = ClosureItem(HistoryLabel.text(title: tab.label, url: tab.url)) { pick(tab.id) }
            row.representedObject = tab.id
            if let icon = current?.icons[tab.id]?.copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                row.image = icon
            }
            list.addItem(row)
        }
    }
}

extension BrowserWindow: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        restoreAddress()
        if page != nil { focusPage() }
        return true
    }

    // Return ends editing before the field sends its action, so the site comes back a turn later, once the typed URL is read.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = addressField, notification.object as AnyObject? === field else { return }
        DispatchQueue.main.async { [weak self] in
            if field.currentEditor() == nil { self?.restoreAddress() }
        }
    }
}

extension BrowserWindow: PageBackPresenter {
    func canLeaveBack(_ page: HushPage) -> Bool { page === self.page && openerOfShownTab != nil }

    func leaveBack(_ page: HushPage) {
        if page === self.page { returnToOpener() }
    }
}
