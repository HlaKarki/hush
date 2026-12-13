import AppKit

// The Extensions menu's commands and the puzzle list's, which share one path each.
extension BrowserWindow {
    private func extensionID(_ sender: Any?) -> String? { (sender as? NSMenuItem)?.representedObject as? String }

    @objc func runExtension(_ sender: Any?) {
        guard let id = extensionID(sender) else { return }
        runExtension(id: id)
    }

    // The popup hangs from the extension's toolbar button, or from the puzzle button when the button isn't there.
    func runExtension(id: String) {
        guard let browser = shownBrowser, let bar = shell?.toolbar.extensionBar, browser.actions.contains(where: { $0.id == id }) else { return }
        let anchor: NSView = bar.buttons[id].flatMap { $0.isHidden ? nil : $0 } ?? bar.more
        extensionPopups?.run(id, from: anchor, in: browser)
    }

    @objc func extensionOptions(_ sender: Any?) {
        guard let id = extensionID(sender), let browser = shownBrowser, let page else { return }
        _ = browser.profile.openExtensionOptions(id, from: page)
    }

    @objc func pinExtension(_ sender: Any?) {
        guard let id = extensionID(sender), let browser = shownBrowser, let action = browser.actions.first(where: { $0.id == id }) else { return }
        if action.pinned == nil { browser.pin(id) } else { browser.unpin(id) }
    }

    @objc func toggleExtension(_ sender: Any?) {
        guard let id = extensionID(sender), let profile = shownBrowser?.profile,
              let item = profile.installedExtensions().first(where: { $0.id == id }) else { return }
        Task { _ = await profile.setExtension(id, on: !item.enabled) }
    }

    @objc func findExtensions(_ sender: Any?) { openInNewTab(app.storeHome.absoluteString) }

    func validateExtension(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(runExtension(_:)), let id = extensionID(item) else { return true }
        return shownBrowser?.actions.first { $0.id == id }?.enabled ?? false
    }

    func makeExtensionList() -> ExtensionList {
        let list = ExtensionList()
        list.onRun = { [weak self] id in self?.runExtension(id: id) }
        list.onPin = { [weak self] id, on in
            if on { self?.shownBrowser?.pin(id) } else { self?.shownBrowser?.unpin(id) }
        }
        list.onPrivate = { [weak self] id in self?.shownBrowser?.profile.setExtensionPrivate(id, true) ?? false }
        list.canFind = !isPrivate
        list.onManage = { [weak self] in self?.manageExtensions(nil) }
        list.onStore = { [weak self] in self?.findExtensions(nil) }
        list.onClosed = { [weak self] in self?.shell?.toolbar.extensionBar.more.lit = false }
        return list
    }

    func toggleExtensionList() {
        guard let shell, let list = extensionListLater?.view else { return }
        let more = shell.toolbar.extensionBar.more
        if list.shown { return list.dismiss() }
        list.show(shownBrowser?.actions ?? [], off: shownBrowser?.offHere ?? [], under: more, in: shell)
        more.lit = true
    }

    // The puzzle button's own click closes the list, so a click on it here would close it and open it again.
    func extensionListMouseDown(_ event: NSEvent) {
        guard let list = extensionListLater?.made, list.shown, event.window === window, let shell else { return }
        let point = shell.convert(event.locationInWindow, from: nil)
        let more = shell.toolbar.extensionBar.more
        if list.frame.contains(point) || more.convert(more.bounds, to: shell).contains(point) { return }
        list.dismiss()
    }

    func closeExtensionListOnEscape() -> Bool {
        guard let list = extensionListLater?.made, list.shown else { return false }
        list.dismiss()
        return true
    }
}
