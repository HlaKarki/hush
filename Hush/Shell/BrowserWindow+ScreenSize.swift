import AppKit
import HushCore

extension BrowserWindow {
    @objc func toggleScreenSize(_ sender: Any?) {
        guard let page, claudeTask == nil, linkPeek == nil, let store = app.screenSizes else { return NSSound.beep() }
        if page.screen != nil { return endScreen(page) }
        let bar = ScreenBar()
        bar.saved = { [weak store] in store?.saved ?? [] }
        store.follow(bar)
        wire(bar, to: page)
        page.setScreen(ScreenMode(size: store.last), chrome: bar)
        screenChanged()
    }

    private func wire(_ bar: ScreenBar, to page: HushPage) {
        bar.onPick = { [weak self, weak page] item in self?.screenPicked(item, on: page) }
        bar.onSize = { [weak self, weak page] size in self?.change(page) { $0.size = size } }
        bar.onRotate = { [weak self, weak page] in self?.change(page) { $0.size = $0.size.rotated } }
        bar.onChoice = { [weak self, weak page] choice in self?.change(page) { $0.choice = choice } }
        bar.onAgent = { [weak self, weak page] on in self?.screenAgent(on, on: page) }
        bar.onDone = { [weak self, weak page] in self?.endScreen(page) }
        bar.onResize = { [weak self, weak page] size, ended in
            guard let page, page.screen != nil else { return }
            page.resizeScreen(size, refit: ended)
            if ended { self?.app.screenSizes?.last = ScreenFit.clamped(size) }
        }
        bar.onCommitted = { [weak self] in self?.focusPage() }
        bar.onPlaced = { [weak self] in self?.clearFindOfStrips() }
    }

    func screenPicked(_ item: ScreenSizeItem, on target: HushPage? = nil) {
        guard let page = target ?? page, let mode = page.screen, let store = app.screenSizes else { return }
        switch item {
        case .device(let device): change(page) { $0.size = device.size }
        case .saved(let size): change(page) { $0.size = size }
        case .save: store.save(mode.size)
        case .remove: store.remove(mode.size)
        case .fill: endScreen(page)
        }
    }

    func screenAgent(_ on: Bool, on target: HushPage? = nil) {
        change(target ?? page) { $0.phoneAgent = on }
    }

    func endScreen(_ target: HushPage? = nil) {
        guard let page = target ?? page, page.screen != nil else { return }
        page.setScreen(nil)
        screenChanged()
    }

    private func change(_ page: HushPage?, _ edit: (inout ScreenMode) -> Void) {
        guard let page, var mode = page.screen else { return }
        edit(&mode)
        mode.size = ScreenFit.clamped(mode.size)
        app.screenSizes?.last = mode.size
        page.setScreen(mode)
    }

    // The find bar and toasts sit under the size bar of any shown pane, and the zoom badge gives way to the fit percent.
    func screenChanged() {
        clearFindOfStrips()
        showZoom()
    }

    var screenStrips: [NSView] {
        shownPanes.compactMap { ($0.screenChrome as? ScreenBar)?.strip }.filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
    }

    func clearFindOfStrips() {
        guard let top = findTop, let card = shell?.card else { return }
        card.superview?.layoutSubtreeIfNeeded()
        let width: CGFloat = 340, inset: CGFloat = 10
        let under = screenStrips.contains { strip in
            let frame = strip.convert(strip.bounds, to: card)
            let place = card.isFlipped ? inset : card.bounds.height - inset - 38
            return frame.intersects(CGRect(x: card.bounds.width - inset - width, y: place, width: width, height: 38))
        }
        let wanted = inset + (under ? ScreenFit.barHeight : 0)
        if top.constant != wanted { top.constant = wanted }
    }
}
