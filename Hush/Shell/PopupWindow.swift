import AppKit

// A window.open popup, such as an OAuth sign-in. It shows one page and no address field, like Arc's popups.
@MainActor
final class PopupWindow: NSObject, NSWindowDelegate, PageWebDialogPresenter {
    let browser: HushBrowser
    // Spaces can share the popup's profile, so the shell names the Space it opened from.
    var space: String?
    // Two windows can show one Space, so the browser it opened from names its owner.
    weak var home: HushBrowser?
    let window: HushWindow
    let dialogs: CardDialog
    private var closing = false
    private let container = NSView()
    let overlay = WebDialogOverlay()
    let prompt = PermissionPrompt()
    private(set) weak var page: HushPage?

    init(browser: HushBrowser, offscreen: Bool) {
        self.browser = browser
        let size = browser.initialFrame?.size ?? NSSize(width: 520, height: 640)
        window = HushWindow(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        dialogs = CardDialog(window: window)
        super.init()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = container
        overlay.frame = container.bounds
        overlay.autoresizingMask = [.width, .height]
        container.addSubview(overlay)
        prompt.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(prompt, positioned: .below, relativeTo: overlay)
        NSLayoutConstraint.activate([
            prompt.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            prompt.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            prompt.widthAnchor.constraint(equalToConstant: 300),
        ])
        prompt.onPlace = { [weak self] _, _ in self?.fitPrompt() }
        dialogs.view.frame = container.bounds
        dialogs.view.autoresizingMask = [.width, .height]
        container.addSubview(dialogs.view)
        dialogs.onAnswered = { [weak self] in self?.focusPage() }
        browser.setWindow(window)
        browser.onNewPage = { [weak self] page, _, _, _ in self?.show(page) }
        browser.onPageClosed = { [weak self] _ in
            guard let self, self.browser.pages.isEmpty else { return }
            self.browser.close()
        }
        if let page = browser.pages.last { show(page) }
        if offscreen {
            window.placeOffscreen = true
            window.setFrameOrigin(NSPoint(x: -20000, y: 0))
            window.orderFrontRegardless()
        } else {
            window.center()
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func show(_ page: HushPage) {
        page.dialogs = dialogs
        page.webDialogs = self
        page.permissions = prompt
        page.onChange = { [weak self] changed in
            guard let self else { return }
            window.title = changed.title.flatMap { $0.isEmpty ? nil : $0 } ?? changed.url?.host() ?? "Hush"
            if window.firstResponder === window { focusPage() }
        }
        if let old = self.page, old !== page { old.hostView.removeFromSuperview() }
        self.page = page
        page.hostView.translatesAutoresizingMaskIntoConstraints = true
        page.hostView.autoresizingMask = [.width, .height]
        page.hostView.frame = container.bounds
        container.addSubview(page.hostView, positioned: .below, relativeTo: prompt)
        prompt.show(for: page)
        focusPage()
    }

    private func focusPage() {
        guard let page, !dialogs.focus() else { return }
        window.focusPage(in: overlay.dialog?.hostView ?? page.hostView)
    }

    // A pop-up is often smaller than what shows over its page, so the window grows to fit that, keeping its top left.
    private func grow(toFit needed: NSSize) {
        let content = window.contentRect(forFrameRect: window.frame)
        let size = NSSize(width: max(content.width, needed.width), height: max(content.height, needed.height))
        guard size != content.size else { return }
        var frame = window.frameRect(forContentRect: NSRect(origin: content.origin, size: size))
        frame.origin.y = window.frame.maxY - frame.height
        window.setFrame(window.constrainFrameRect(frame, to: window.screen), display: true)
    }

    private func fitPrompt() {
        let size = prompt.fittingSize
        grow(toFit: NSSize(width: size.width + 20, height: size.height + 20))
    }

    // MARK: PageWebDialogPresenter

    func show(_ dialog: PageWebDialog, for page: HushPage) {
        let margin = 2 * WebDialogOverlay.margin
        grow(toFit: NSSize(width: dialog.minimumSize.width + margin, height: dialog.minimumSize.height + margin))
        overlay.present(dialog, over: page.hostView, in: window)
    }

    func closed(_ dialog: PageWebDialog, for page: HushPage) {
        guard overlay.dialog === dialog else { return }
        overlay.dismiss(dialog, giving: page.hostView, in: window, onlyIfFocused: false)
    }

    // The engine closed the browser (window.close() or quit), so only the window is left to go.
    func browserClosed() {
        closing = true
        window.close()
    }

    @objc func closeActiveTab(_ sender: Any?) {
        window.performClose(sender)
    }

    func windowWillClose(_ notification: Notification) {
        guard !closing else { return }
        closing = true
        browser.closeAllPages()
        browser.close()
    }
}
