import AppKit

// The toolbar's row of pinned extension icons, with a puzzle button for the ones that don't show.
@MainActor
final class ExtensionBar: NSView {
    private static let size: CGFloat = 28
    static let floor = size
    private static let gap: CGFloat = 4

    var onRun: ((String, NSView) -> Void)?
    var onUnpin: ((String) -> Void)?
    var onManage: ((String?) -> Void)?
    // Whether every Space has the extension, or nil for one Hush can't add to the other Spaces.
    var isShared: ((String) -> Bool?)?
    var onShare: ((String) -> Void)?

    private(set) var actions: [ExtensionAction] = []
    private(set) var buttons: [String: ExtensionButton] = [:]
    private(set) var shown: [String] = []
    let more = ExtensionButton(id: "")
    var lit: String? { didSet { for (id, button) in buttons { button.lit = id == lit } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        more.image = NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: "Extensions")
        more.toolTip = "Extensions"
        more.onClick = { [weak self] in self?.showMore() }
        more.menuProvider = { [weak self] in self?.moreMenu() }
        addSubview(more)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private var pinned: [ExtensionAction] { actions.filter { $0.pinned != nil }.sorted { $0.pinned! < $1.pinned! } }
    private static func fits(_ count: Int) -> CGFloat { CGFloat(count) * size + CGFloat(max(0, count - 1)) * gap }

    // The width that shows every pinned icon, and the puzzle button when an extension isn't pinned.
    var wanted: CGFloat {
        guard !actions.isEmpty else { return 0 }
        let count = pinned.count
        return count < actions.count ? Self.fits(count + 1) : Self.fits(count)
    }

    func update(_ next: [ExtensionAction]) {
        guard next != actions else { return }
        actions = next
        let ids = Set(next.map(\.id))
        for (id, button) in buttons where !ids.contains(id) {
            button.removeFromSuperview()
            buttons[id] = nil
        }
        for action in next {
            let button = buttons[action.id] ?? {
                let made = ExtensionButton(id: action.id)
                made.onClick = { [weak self, unowned made] in self?.onRun?(made.id, made) }
                made.menuProvider = { [weak self] in self?.menu(for: action.id) }
                addSubview(made)
                buttons[action.id] = made
                return made
            }()
            button.image = action.icon
            button.toolTip = action.tooltip.isEmpty ? action.name : action.tooltip
            button.setAccessibilityLabel(action.name)
            button.dimmed = !action.enabled
        }
        needsLayout = true
    }

    // Pinned icons go in pinned order until the row is full, and the puzzle button shows whenever one is left out.
    override func layout() {
        super.layout()
        let pinned = pinned
        var count = pinned.count
        let hidesSome = { count < self.actions.count }
        let used = { Self.fits(count + (hidesSome() ? 1 : 0)) }
        while count > 0, used() > bounds.width { count -= 1 }
        shown = pinned.prefix(count).map(\.id)
        let y = (bounds.height - Self.size) / 2
        // Ask Claude is at the row's right, so the icons keep to that end when some are left out.
        var x = bounds.width - used()
        for button in buttons.values { button.isHidden = true }
        for id in shown {
            guard let button = buttons[id] else { continue }
            button.isHidden = false
            button.frame = NSRect(x: x, y: y, width: Self.size, height: Self.size)
            x += Self.size + Self.gap
        }
        more.isHidden = !hidesSome()
        more.frame = NSRect(x: x, y: y, width: Self.size, height: Self.size)
    }

    var leftOut: [ExtensionAction] { actions.filter { !shown.contains($0.id) } }

    private func showMore() {
        guard let menu = moreMenu() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.maxY + 4), in: more)
    }

    private func moreMenu() -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in leftOut {
            let item = ClosureItem(action.name) { [weak self] in
                guard let self else { return }
                self.onRun?(action.id, self.more)
            }
            item.image = action.icon.map { icon in
                let small = icon.copy() as! NSImage
                small.size = NSSize(width: 16, height: 16)
                return small
            }
            item.isEnabled = action.enabled
            menu.addItem(item)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        // A row here runs its extension, so sharing the ones that don't show gets a submenu of its own.
        let shares = NSMenu()
        for action in leftOut {
            guard let shared = isShared?(action.id) else { continue }
            let title = shared ? "Remove “\(action.name)” from Other Spaces" : "Add “\(action.name)” to All Spaces"
            shares.addItem(ClosureItem(title) { [weak self] in self?.onShare?(action.id) })
        }
        if !shares.items.isEmpty {
            let item = NSMenuItem(title: "All Spaces", action: nil, keyEquivalent: "")
            item.submenu = shares
            menu.addItem(item)
        }
        menu.addItem(ClosureItem("Manage Extensions") { [weak self] in self?.onManage?(nil) })
        return menu
    }

    private func menu(for id: String) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureItem("Unpin") { [weak self] in self?.onUnpin?(id) })
        if let shared = isShared?(id) {
            menu.addItem(ClosureItem(shared ? "Remove from Other Spaces" : "Add to All Spaces") { [weak self] in self?.onShare?(id) })
        }
        menu.addItem(ClosureItem("Manage Extension") { [weak self] in self?.onManage?(id) })
        return menu
    }
}

@MainActor
final class ExtensionButton: HoverView {
    override class var trackingActive: NSTrackingArea.Options { .activeInActiveApp }
    let id: String
    var onClick: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var image: NSImage? {
        didSet {
            tinted = nil
            needsDisplay = true
        }
    }
    // The handler reads the color at each draw, so the tinted copy is made once per image and still follows the appearance.
    private var tinted: NSImage?
    var dimmed = false { didSet { if dimmed != oldValue { needsDisplay = true } } }
    var lit = false { didSet { if lit != oldValue { needsDisplay = true } } }

    init(id: String) {
        self.id = id
        super.init(frame: .zero)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if lit || hovered {
            NSColor.labelColor.withAlphaComponent(lit ? 0.14 : 0.08).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        guard let image else { return }
        let side: CGFloat = 18
        let rect = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        if image.isTemplate {
            let copy = tinted ?? NSImage(size: image.size, flipped: false) { frame in
                image.draw(in: frame)
                NSColor.secondaryLabelColor.set()
                frame.fill(using: .sourceAtop)
                return true
            }
            tinted = copy
            copy.draw(in: rect)
        } else {
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: dimmed ? 0.4 : 1, respectFlipped: true, hints: nil)
        }
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}
