import AppKit
import HushCore

// Arc's Little Arc: a small window for a quick lookup on one Space's profile, which adds a tab only when the user opens it there.
@MainActor
final class LittleWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate, NSMenuDelegate, PageWebDialogPresenter {
    static let size = NSSize(width: 760, height: 620)
    static let minimum = NSSize(width: 420, height: 320)

    let space: Space
    // A private window is a Little window on the Space's incognito profile, and its regular profile's folder keys it.
    let privateFolder: String?
    var isPrivate: Bool { privateFolder != nil }
    let window: HushWindow
    private(set) var browser: HushBrowser!
    let field = LittleField()
    private(set) var open: DialogButton!
    private(set) var chevron: MenuButton!
    let privateLabel = NSTextField(labelWithString: "Private")
    let prompt = PermissionPrompt()
    let overlay = WebDialogOverlay()
    let toast = Toast()
    private(set) var dialogs: CardDialog!
    private let root = LittleRoot()
    private let pill = PillView()
    let insecure = InsecureBadge()
    private var fieldToPill: NSLayoutConstraint!
    private var fieldToBadge: NSLayoutConstraint!
    private let card = CardView()
    private(set) weak var page: HushPage?
    private var synced = ""
    private var savedAddress: URL?
    private var closing = false
    var isClosed: Bool { closing }
    var onOpen: ((LittleWindow) -> Void)?
    var onOpenIn: ((LittleWindow, _ space: String) -> Void)?
    var onAlwaysOpen: ((LittleWindow, _ space: String) -> Void)?
    var spaces: () -> [Space] = { [] }
    var onTab: ((HushPage, _ foreground: Bool) -> Void)?
    var onClosed: ((LittleWindow) -> Void)?
    // tabs.json keeps each Little window's address, so only an address change asks for a save.
    var onChange: (() -> Void)?

    static let privateTint = NSColor(calibratedRed: 0.36, green: 0.34, blue: 0.44, alpha: 1)

    init(space: Space, tint: NSColor, frame: NSRect, offscreen: Bool, privateFolder: String? = nil, focus: Bool = true,
         browser make: (NSWindow) -> HushBrowser) {
        self.space = space
        self.privateFolder = privateFolder
        window = HushWindow(contentRect: NSRect(origin: .zero, size: frame.size),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.minSize = Self.minimum
        window.delegate = self
        window.title = privateFolder == nil ? space.name : "Private"
        if privateFolder != nil { window.appearance = NSAppearance(named: .darkAqua) }
        root.tint = privateFolder == nil ? tint : Self.privateTint
        window.contentView = root
        dialogs = CardDialog(window: window)
        dialogs.onAnswered = { [weak self] in self?.focusPage() }
        build()
        browser = make(window)
        wire(browser)
        if offscreen {
            window.placeOffscreen = true
            window.setFrame(NSRect(origin: NSPoint(x: -20000, y: 0), size: frame.size), display: false)
            window.orderFrontRegardless()
        } else {
            window.setFrame(frame, display: false)
            if focus { window.makeKeyAndOrderFront(nil) } else { window.orderFront(nil) }
        }
    }

    private func wire(_ browser: HushBrowser) {
        browser.onNewPage = { [weak self] page, foreground, _, _ in self?.onTab?(page, foreground) }
        browser.onPageClosed = { [weak self] closed in
            guard let self, closed === page else { return }
            window.close()
        }
    }

    // The engine brings a window's page back in a browser of its own, so the window takes that browser and lets its empty one go.
    // A window the user closed while the restore ran has nothing to show it in, so the restored browser goes too.
    func adopt(_ restored: HushBrowser) -> Bool {
        guard !closing else {
            restored.closeAllPages()
            restored.close()
            return false
        }
        let asking = browser!
        asking.onNewPage = nil
        asking.onPageClosed = nil
        browser = restored
        wire(restored)
        asking.close()
        return true
    }

    private func build() {
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = "Search or enter address"
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.target = self
        field.action = #selector(go(_:))
        field.delegate = self
        field.onFocus = { [weak self] in self?.editAddress() }
        open = DialogButton(title: "Open in \(space.name)", role: .primary, compact: true)
        open.symbol = "arrow.up.forward.app"
        open.onClick = { [weak self] in self.map { $0.onOpen?($0) } }
        open.toolTip = MenuCommands.tip("Open in \(space.name)", #selector(AppController.expandPeek(_:)))
        chevron = MenuButton()
        chevron.items.delegate = self
        chevron.toolTip = "Open in another Space"
        chevron.setAccessibilityLabel("Open in Another Space")
        prompt.isHidden = true
        privateLabel.font = .systemFont(ofSize: 12, weight: .medium)
        privateLabel.textColor = .secondaryLabelColor
        // A private page has no Space to move into, so the label takes the buttons' place.
        let trailing: [NSView] = isPrivate ? [privateLabel] : [open, chevron]
        for view in [pill, card, prompt, toast] + trailing {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        field.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(field)
        insecure.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(insecure)
        fieldToPill = field.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -8)
        fieldToBadge = field.trailingAnchor.constraint(equalTo: insecure.leadingAnchor, constant: -6)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(overlay)
        dialogs.view.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(dialogs.view)
        let toastTop = toast.topAnchor.constraint(equalTo: card.topAnchor, constant: ToastPlacement.margin)
        toast.top = toastTop
        toast.drop = { [weak card, weak prompt, weak dialogs] size in
            card.map { Toast.top(size, in: $0, under: [prompt, dialogs?.view.shownPanel]) } ?? ToastPlacement.margin
        }
        prompt.onShown = { [weak toast] in toast?.settle() }
        dialogs.view.onShown = { [weak toast] in toast?.settle() }
        NSLayoutConstraint.activate([
            // The traffic lights sit at the left of the bar, so the field starts after them.
            pill.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 80),
            pill.topAnchor.constraint(equalTo: root.topAnchor, constant: 5),
            pill.heightAnchor.constraint(equalToConstant: 26),
            field.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 8),
            fieldToPill,
            field.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            insecure.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -8),
            insecure.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            card.topAnchor.constraint(equalTo: root.topAnchor, constant: 36),
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            card.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
            prompt.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            prompt.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            prompt.widthAnchor.constraint(equalToConstant: 300),
            overlay.topAnchor.constraint(equalTo: card.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            overlay.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            dialogs.view.topAnchor.constraint(equalTo: card.topAnchor),
            dialogs.view.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            dialogs.view.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            dialogs.view.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            toast.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            toastTop,
            toast.widthAnchor.constraint(lessThanOrEqualTo: card.widthAnchor, constant: -32),
            toast.heightAnchor.constraint(equalToConstant: 32),
        ])
        if isPrivate {
            NSLayoutConstraint.activate([
                privateLabel.leadingAnchor.constraint(equalTo: pill.trailingAnchor, constant: 10),
                privateLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
                privateLabel.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            ])
            privateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        } else {
            NSLayoutConstraint.activate([
                open.leadingAnchor.constraint(equalTo: pill.trailingAnchor, constant: 8),
                open.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -2),
                open.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
                chevron.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
                chevron.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            ])
        }
    }

    func show(_ page: HushPage) {
        self.page = page
        page.dialogs = dialogs
        page.webDialogs = self
        page.permissions = prompt
        page.onChange = { [weak self] changed in self?.changed(changed) }
        page.hostView.translatesAutoresizingMaskIntoConstraints = true
        page.hostView.autoresizingMask = [.width, .height]
        page.hostView.frame = card.bounds
        card.addSubview(page.hostView, positioned: .below, relativeTo: overlay)
        prompt.show(for: page)
        changed(page)
    }

    var address: String { field.stringValue }
    var fieldFocused: Bool { field.currentEditor() != nil }

    func focusField() {
        window.makeFirstResponder(field)
        editAddress()
    }

    func focusPage() {
        guard let page, !dialogs.focus() else { return }
        window.focusPage(in: overlay.dialog?.hostView ?? page.hostView)
    }

    // Focus alone doesn't block the update, only text the user typed and hasn't sent yet.
    private func changed(_ page: HushPage) {
        guard page === self.page else { return }
        if page.address != savedAddress {
            savedAddress = page.address
            onChange?()
        }
        if let url = page.address, !fieldFocused || field.stringValue == synced {
            let shown = fieldFocused ? AddressInput.full(url) : AddressInput.display(url)
            field.stringValue = shown
            synced = shown
        }
        window.title = page.title.flatMap { $0.isEmpty ? nil : $0 } ?? page.url?.host() ?? (isPrivate ? "Private" : space.name)
        let marked = page.security == .insecure
        if insecure.isHidden == marked {
            insecure.isHidden = !marked
            NSLayoutConstraint.deactivate([marked ? fieldToPill : fieldToBadge])
            NSLayoutConstraint.activate([marked ? fieldToBadge : fieldToPill])
        }
        // A cross-process navigation swaps the engine's view and AppKit drops focus to the window, so put it back.
        if window.firstResponder === window { focusPage() }
    }

    // Like the toolbar's field, it shows the site until the user edits it, then the whole URL with all of it selected.
    private func editAddress() {
        guard let url = page?.address, field.stringValue == synced else { return }
        field.stringValue = AddressInput.full(url)
        synced = field.stringValue
        // A click places the caret after focus arrives, so the select-all waits for the click to finish.
        DispatchQueue.main.async { [weak self] in self?.field.currentEditor()?.selectAll(nil) }
    }

    private func restoreAddress() {
        let shown = page?.address.map(AddressInput.display) ?? ""
        field.stringValue = shown
        synced = shown
    }

    @objc private func go(_ sender: NSTextField) {
        guard let url = AddressInput.resolve(sender.stringValue), let page else { return NSSound.beep() }
        page.load(url)
        focusPage()
    }

    // The page's site and the Spaces change while the window is open, so the items are built each time the menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === chevron.items else { return }
        menu.removeAllItems()
        let all = spaces()
        for other in all where other.id != space.id {
            menu.addItem(ClosureItem("Open in \(other.name)") { [weak self] in self.map { $0.onOpenIn?($0, other.id) } })
        }
        guard let site = page?.address?.host().flatMap({ SiteList.parse($0).first }) else { return }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let choices = NSMenu()
        for each in all {
            choices.addItem(ClosureItem(each.name) { [weak self] in self.map { $0.onAlwaysOpen?($0, each.id) } })
        }
        let always = NSMenuItem(title: "Always Open \(site) In", action: nil, keyEquivalent: "")
        always.submenu = choices
        menu.addItem(always)
    }

    // The page leaves for a Space's browser, so the window lets go of it before it closes.
    func release() {
        guard let page else { return }
        prompt.show(for: nil)
        page.dialogs = nil
        page.webDialogs = nil
        page.permissions = nil
        page.onChange = nil
        page.hostView.removeFromSuperview()
        self.page = nil
    }

    // MARK: PageWebDialogPresenter

    // The page can't leave with its preview up, so the buttons that move it wait until the preview ends.
    func show(_ dialog: PageWebDialog, for page: HushPage) {
        guard page === self.page else { return }
        open.isEnabled = false
        chevron.isEnabled = false
        overlay.present(dialog, in: window)
    }

    func closed(_ dialog: PageWebDialog, for page: HushPage) {
        guard overlay.dialog === dialog else { return }
        open.isEnabled = true
        chevron.isEnabled = true
        overlay.dismiss(dialog, giving: page.hostView, in: window, onlyIfFocused: true)
    }

    // The engine closed the browser (window.close() or quit), so only the window is left to go.
    func browserClosed() {
        closing = true
        window.close()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        restoreAddress()
        if page?.address != nil { focusPage() }
        return true
    }

    // Return ends editing before the field sends its action, so the site comes back a turn later, once the typed URL is read.
    func controlTextDidEndEditing(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !fieldFocused else { return }
            restoreAddress()
        }
    }

    func windowWillClose(_ notification: Notification) {
        onClosed?(self)
        guard !closing else { return }
        closing = true
        browser.closeAllPages()
        browser.close()
    }
}

// The bar takes the Space's color, like the main window's frame around the card.
final class LittleRoot: NSView {
    var tint: NSColor = .systemBlue { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = (NSColor.windowBackgroundColor.blended(withFraction: 0.22, of: tint) ?? .windowBackgroundColor).cgColor
    }
}

// Focus arrives before editing starts, so the field hears it here to show the whole URL as soon as the user clicks or presses Cmd+L.
final class LittleField: NSTextField {
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { onFocus?() }
        return took
    }
}
