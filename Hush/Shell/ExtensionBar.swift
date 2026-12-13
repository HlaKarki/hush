import AppKit

@MainActor
final class ExtensionBar: NSView {
    private static let size: CGFloat = 28
    static let floor = size
    private static let gap: CGFloat = 4

    var onRun: ((String, NSView) -> Void)?
    var onUnpin: ((String) -> Void)?
    var onManage: ((String?) -> Void)?
    var onMore: (() -> Void)?

    private(set) var actions: [ExtensionAction] = []
    private(set) var buttons: [String: ExtensionButton] = [:]
    private(set) var shown: [String] = []
    let more = ExtensionButton(id: "")
    var lit: String? { didSet { for (id, button) in buttons { button.lit = id == lit } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        more.image = NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: "Extensions")
        more.toolTip = "Extensions"
        more.onClick = { [weak self] in self?.onMore?() }
        addSubview(more)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private var pinned: [ExtensionAction] { actions.filter { $0.pinned != nil }.sorted { $0.pinned! < $1.pinned! } }
    private static func fits(_ count: Int) -> CGFloat { CGFloat(count) * size + CGFloat(max(0, count - 1)) * gap }

    // The width that shows every pinned icon and the puzzle button, which stays with no extension too.
    var wanted: CGFloat { Self.fits(pinned.count + 1) }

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

    // Pinned icons go in pinned order until the row is full, and the puzzle button always ends it.
    override func layout() {
        super.layout()
        let pinned = pinned
        var count = pinned.count
        while count > 0, Self.fits(count + 1) > bounds.width { count -= 1 }
        shown = pinned.prefix(count).map(\.id)
        let y = (bounds.height - Self.size) / 2
        // Ask Claude is at the row's right, so the icons keep to that end when some are left out.
        var x = bounds.width - Self.fits(count + 1)
        for button in buttons.values { button.isHidden = true }
        for id in shown {
            guard let button = buttons[id] else { continue }
            button.isHidden = false
            button.frame = NSRect(x: x, y: y, width: Self.size, height: Self.size)
            x += Self.size + Self.gap
        }
        more.frame = NSRect(x: x, y: y, width: Self.size, height: Self.size)
    }

    private func menu(for id: String) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureItem("Unpin") { [weak self] in self?.onUnpin?(id) })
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
        let fraction: CGFloat = dimmed ? 0.4 : 1
        if image.isTemplate {
            // A symbol keeps its own size and shape, as the toolbar's other icons do, so only one wider than the slot shrinks.
            let scale = min(1, side / max(image.size.width, image.size.height, 1))
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            let rect = centerScanRect(NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
            let copy = tinted ?? NSImage(size: image.size, flipped: false) { frame in
                image.draw(in: frame)
                NSColor.secondaryLabelColor.set()
                // The label colors are translucent, so the tint replaces the symbol's black instead of painting over it.
                frame.fill(using: .sourceIn)
                return true
            }
            tinted = copy
            copy.draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraction, respectFlipped: true, hints: nil)
        } else {
            let rect = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraction, respectFlipped: true, hints: nil)
        }
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}
