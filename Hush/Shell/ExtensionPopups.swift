import AppKit

// The one extension popup the window shows, under the icon that opened it.
@MainActor
final class ExtensionPopups {
    private(set) var shown: ExtensionPopupView?
    private var asked: (id: String, anchor: NSView)?
    private let root: ShellView
    private weak var window: NSWindow?
    // The command bar stays on top, so a popup goes in below it.
    weak var below: NSView?
    var focusPage: (() -> Void)?

    init(root: ShellView, window: NSWindow) {
        self.root = root
        self.window = window
    }

    private var bar: ExtensionBar { root.toolbar.extensionBar }

    // A second click on the icon that opened the popup closes it, the way Chrome's toolbar does.
    func run(_ id: String, from anchor: NSView, in browser: HushBrowser) {
        if let shown, shown.popup.id == id { return close("same icon") }
        close("another extension")
        asked = (id, anchor)
        browser.runAction(id)
    }

    // A popup can also open from an extension's keyboard command, so one nobody clicked for sits under its icon.
    func arrived(_ popup: ExtensionPopup, from browser: HushBrowser, current: Bool) {
        guard current else {
            Log.line("extension popup from \(popup.id) closed, since its Space isn't showing")
            return popup.discard()
        }
        close("another popup")
        let anchor = asked?.id == popup.id ? asked?.anchor : bar.buttons[popup.id].flatMap { $0.isHidden ? nil : $0 } ?? bar.more
        asked = nil
        let view = ExtensionPopupView(popup: popup, browser: browser, anchor: anchor)
        root.addSubview(view, positioned: .below, relativeTo: below)
        view.place(in: root)
        var focused = false
        popup.onResize = { [weak self, weak view] in
            guard let self, let view, self.shown === view else { return }
            view.place(in: self.root)
            // The engine's view for the page often isn't there until the first resize, so focus waits for it too.
            if !focused { focused = self.focusPopup() }
        }
        shown = view
        bar.lit = popup.id
        focused = focusPopup()
        Log.line("extension popup opened: \(popup.id)")
    }

    func close(_ reason: String) {
        guard let view = shown else { return }
        view.browser?.closePopup(view.popup)
        tearDown(view, reason: reason)
    }

    // The popup closed itself, so only its view goes.
    func closed(_ popup: ExtensionPopup) {
        guard let view = shown, view.popup === popup else { return }
        tearDown(view, reason: "the popup closed itself")
    }

    func mouseDown(_ event: NSEvent) {
        guard let view = shown, event.window === window, let frameView = root.superview else { return }
        if view.frame.contains(root.convert(event.locationInWindow, from: nil)) { return }
        // The click on the popup's own icon closes it there, so it doesn't close here and open again.
        var hit = root.hitTest(frameView.convert(event.locationInWindow, from: nil))
        while let candidate = hit {
            if let button = candidate as? ExtensionButton, button.id == view.popup.id { return }
            hit = candidate.superview
        }
        close("click outside")
    }

    func escape() -> Bool {
        guard let view = shown, holdsFocus(view) else { return false }
        close("escape")
        return true
    }

    func holdsFocus(_ view: ExtensionPopupView) -> Bool {
        (window?.firstResponder as? NSView)?.isDescendant(of: view.popup.hostView) ?? false
    }

    private func focusPopup() -> Bool {
        guard let view = shown, let window else { return false }
        return window.focusPage(in: view.popup.hostView) != nil
    }

    private func tearDown(_ view: ExtensionPopupView, reason: String) {
        // A popup that closes itself takes its view out first, which leaves the window holding focus.
        let hadFocus = holdsFocus(view) || window?.firstResponder === window
        shown = nil
        view.popup.onResize = nil
        view.removeFromSuperview()
        bar.lit = nil
        Log.line("extension popup closed: \(reason)")
        if hadFocus { focusPage?() }
    }
}

// The popup's page in a rounded card, kept to Chromium's 25 to 800 by 25 to 600 points and inside the window.
@MainActor
final class ExtensionPopupView: NSView {
    let popup: ExtensionPopup
    private(set) weak var browser: HushBrowser?
    private weak var anchor: NSView?

    init(popup: ExtensionPopup, browser: HushBrowser, anchor: NSView?) {
        self.popup = popup
        self.browser = browser
        self.anchor = anchor
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        autoresizingMask = [.maxXMargin, .minYMargin]
        let host = popup.hostView
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.2).cgColor
    }

    // An icon the row left out has no place of its own, so its popup then sits at the card's top left.
    func place(in root: ShellView) {
        let room = root.bounds.insetBy(dx: 8, dy: 8)
        let width = min(max(popup.size.width, 25), 800, room.width)
        let height = min(max(popup.size.height, 25), 600, room.height)
        let mark: NSRect
        if let anchor, anchor.window != nil, !anchor.isHiddenOrHasHiddenAncestor {
            mark = anchor.convert(anchor.bounds, to: root)
        } else {
            let card = root.card.frame
            mark = NSRect(x: card.minX + 10, y: root.isFlipped ? card.minY : card.maxY, width: 0, height: 0)
        }
        // The icons are at the toolbar's right end, so a popup with no room to its icon's right hangs from the icon's right edge.
        let lead = mark.minX + width <= room.maxX ? mark.minX : mark.maxX - width
        let x = max(room.minX, min(lead, room.maxX - width))
        let y = root.isFlipped ? min(mark.maxY + 6, room.maxY - height) : max(room.minY, mark.minY - 6 - height)
        frame = NSRect(x: x, y: y, width: width, height: height)
    }
}
