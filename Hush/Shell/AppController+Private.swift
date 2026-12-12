import AppKit
import HushCore

extension AppController {
    var privateWindows: [BrowserWindow] { windows.filter(\.isPrivate) }
    var frontPrivate: BrowserWindow? {
        let key = browser.flatMap { $0.isPrivate ? $0 : nil }
        return key ?? (lastKeyed?.isPrivate == true ? lastKeyed : nil) ?? lastPrivate.flatMap { $0.window != nil && windows.contains($0) ? $0 : nil } ?? privateWindows.last
    }

    @objc func newPrivateWindow(_ sender: Any?) {
        Task { await openPrivateWindow(url: nil) }
    }

    @discardableResult
    func openPrivateWindow(url: URL?) async -> BrowserWindow? {
        let space = acting.current?.space ?? spaces.general
        privateCount += 1
        let made = BrowserWindow(app: self, kind: .private, number: privateCount)
        windows.append(made)
        made.build()
        await made.activate(space, startTab: false)
        guard made.current != nil else {
            made.window?.close()
            return nil
        }
        if let url { _ = await made.openURL(url) }
        Log.line("private window \(privateCount) opened in \(space.id)")
        return made
    }

    // A private window takes the link as a foreground tab, and one opens when none is up.
    func openPrivately(_ url: URL) {
        Task {
            guard let window = frontPrivate else { return _ = await openPrivateWindow(url: url) }
            _ = await window.openURL(url)
            window.comeForward()
        }
    }

    // Each further window steps down and right from the last one, so the one behind it still shows.
    func nextPrivateFrame(size: NSSize, minimum: NSSize) -> NSRect {
        if let saved = tabsFile.privateFrame,
           let frame = WindowPlacement.opening(saved: saved.rect, taken: privateWindows.compactMap { $0.window?.frame },
                                               screens: NSScreen.screens.map(\.visibleFrame), minimum: minimum) {
            return frame
        }
        let last = lastBrowser.window?.frame ?? AppController.firstFrame
        return NSRect(x: last.minX + 24, y: last.minY - 24, width: size.width, height: size.height)
    }

    func rememberLittleFrame(_ frame: NSRect) {
        tabsFile.littleFrame = WindowFrame(frame)
        scheduleSave()
    }

    // A private window's frame is the one thing it writes to tabs.json, since it carries no page data.
    func rememberPrivateFrame(_ frame: NSRect) {
        tabsFile.privateFrame = WindowFrame(frame)
        scheduleSave()
    }

    func windowClosed(_ closed: BrowserWindow) {
        windows.removeAll { $0 === closed }
        if lastKeyed === closed { lastKeyed = nil }
        for popup in popups where popup.home.map({ home in closed.spaceTabs.values.contains { $0.browser === home } }) == true {
            popup.window.close()
        }
        if testing, let key = lastBrowser.window as? HushWindow, (NSApp as? HushApplication)?.testKeyWindow === closed.window { standInKey(key) }
        guard closed.isPrivate, privateWindows.isEmpty else { return }
        for folder in Array(engine.privateProfiles.keys) { engine.dropPrivateProfile(folder) }
        privateDownloads = DownloadList()
    }
}

extension BrowserWindow: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard isPrivate else { return }
        for tabs in spaceTabs.values {
            tabs.quitting = true
            tabs.browser.onPageClosed = nil
            tabs.browser.onNewPage = nil
            tabs.browser.closeAllPages()
            tabs.browser.close()
        }
        app.windowClosed(self)
    }
}
