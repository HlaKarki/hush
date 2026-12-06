import AppKit
import HushCore

@MainActor
final class SpaceBarView: NSView {
    weak var sidebar: SidebarView?
    private(set) var buttons: [SpaceButton] = []
    let downloads = DownloadsButton()

    init() {
        super.init(frame: .zero)
        downloads.onClick = { [weak self] in self?.sidebar?.actions?.toggleDownloadsPanel() }
        addSubview(downloads)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func update(_ model: SidebarModel) {
        // The tooltip reads its shortcut from the menu, which a bar made at launch can't see yet.
        if downloads.toolTip == nil { downloads.toolTip = MenuCommands.tip("Downloads", #selector(AppController.toggleDownloads(_:))) }
        downloads.has = !model.downloads.isEmpty
        downloads.ring = model.ring
        if buttons.map(\.space) != model.spaces {
            buttons.forEach { $0.removeFromSuperview() }
            buttons = model.spaces.enumerated().map { place, space in
                let button = SpaceButton(space: space)
                button.toolTip = MenuCommands.tip(space.name, #selector(AppController.selectSpace(_:)), tag: place)
                button.onClick = { [weak self] in self?.sidebar?.actions?.openSpace(space.id) }
                button.menuProvider = { [weak self] in self?.sidebar?.spaceMenu(for: space) }
                addSubview(button)
                return button
            }
            needsLayout = true
        }
        for button in buttons { button.active = button.space.id == model.space }
    }

    override func menu(for event: NSEvent) -> NSMenu? { sidebar?.spaceBarMenu() }

    func dropSpace(at windowPoint: NSPoint) -> String? {
        let point = convert(windowPoint, from: nil)
        return buttons.first { $0.frame.contains(point) }?.space.id
    }

    func mark(_ id: String?) {
        for button in buttons { button.dropTarget = button.space.id == id }
    }

    private var press: (button: SpaceButton, x: CGFloat)?
    private var dragging = false
    private var slot = 0
    private var places: SpaceBarLayout { SpaceBarLayout(count: buttons.count, width: bounds.width, height: bounds.height) }
    private var frames: [CGRect] { places.frames }

    private var landingOrder: [SpaceButton] {
        guard dragging, let moving = press?.button, let from = buttons.firstIndex(of: moving) else { return buttons }
        var order = buttons
        order.remove(at: from)
        order.insert(moving, at: slot)
        return order
    }

    func pressed(_ button: SpaceButton, at windowPoint: NSPoint) {
        press = (button, convert(windowPoint, from: nil).x)
        dragging = false
    }

    // The first Space is General, which never moves, so its button never lifts and no slot opens before it.
    func dragged(to windowPoint: NSPoint) {
        guard let press, let from = buttons.firstIndex(of: press.button), from > 0, buttons.count > 2 else { return }
        let x = convert(windowPoint, from: nil).x
        let frames = frames
        if !dragging {
            guard abs(x - press.x) > 4 else { return }
            dragging = true
            slot = from
            press.button.layer?.zPosition = 1
        }
        press.button.frame.origin.x = min(max(frames[from].minX + x - press.x, frames[1].minX), frames[frames.count - 1].minX)
        let mid = press.button.frame.midX
        let next = max(1, frames.indices.min { abs(frames[$0].midX - mid) < abs(frames[$1].midX - mid) } ?? from)
        guard next != slot else { return }
        slot = next
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            for (button, frame) in zip(landingOrder, frames) where button !== press.button { button.animator().frame = frame }
        }
    }

    func released() {
        defer {
            press = nil
            dragging = false
            needsLayout = true
        }
        guard dragging, let moving = press?.button else { return }
        moving.layer?.zPosition = 0
        if slot != buttons.firstIndex(of: moving) { sidebar?.actions?.moveSpace(moving.space.id, to: slot) }
    }

    override func layout() {
        super.layout()
        let places = places
        downloads.frame = places.downloads
        for (button, frame) in zip(landingOrder, places.frames) where !(dragging && button === press?.button) { button.frame = frame }
    }
}

@MainActor
final class SpaceButton: HoverView {
    let space: SidebarSpace
    var onClick: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var active = false { didSet { if active != oldValue { needsDisplay = true } } }
    var dropTarget = false { didSet { if dropTarget != oldValue { needsDisplay = true } } }
    var hovering: Bool { hovered }
    var lit: Bool { hovering && !dropTarget }
    // A click on the shown Space changes nothing, so its pill shows no hover.
    var plate: CGFloat? { active ? 0.14 : lit ? 0.08 : nil }
    private let shown: SpaceIcon
    private let symbol: NSImage?
    let glyphName: String?
    private var mark: NSColor { SpaceColor.mark(space.color, in: effectiveAppearance) }
    var markHex: String { SpaceColor.hex(mark) }
    var strength: CGFloat { CGFloat(shown.strength(shown: active || dropTarget, hovered: hovering)) }

    init(space: SidebarSpace) {
        self.space = space
        shown = SpaceIcon.shown(space.icon)
        let filled: (name: String, image: NSImage)? = if case .glyph(let icon) = shown { icon.filled } else { nil }
        glyphName = filled?.name
        symbol = filled?.image
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(space.name)
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        if let plate {
            NSColor.labelColor.withAlphaComponent(plate).setFill()
            shape.fill()
        }
        if dropTarget {
            mark.withAlphaComponent(0.25).setFill()
            shape.fill()
        }
        // The bar shrinks its buttons to fit 9 Spaces, so the mark shrinks with its button.
        let scale = min(1, bounds.width / 26)
        func centered(_ size: NSSize) -> NSRect {
            NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        }
        switch shown {
        case .dot:
            mark.withAlphaComponent(strength).setFill()
            NSBezierPath(ovalIn: centered(NSSize(width: 8 * scale, height: 8 * scale))).fill()
        case .text(let icon):
            // An emoji brings its own colors, so only a letter takes the text color.
            let inked = SpaceInk.takesInk(icon)
            let text = NSAttributedString(string: icon, attributes: [
                .font: NSFont.systemFont(ofSize: (inked ? 14 : 15) * scale, weight: .semibold),
                .foregroundColor: NSColor.labelColor.withAlphaComponent(inked ? strength : 1)])
            if !inked { NSGraphicsContext.current?.cgContext.setAlpha(strength) }
            text.draw(in: centered(text.size()))
        case .glyph:
            // An icon in the Space's own color washes out on a sidebar tinted with it, so it takes the text color.
            let style = NSImage.SymbolConfiguration(pointSize: 15 * scale, weight: .medium).applying(.init(paletteColors: [.labelColor]))
            guard let image = symbol?.withSymbolConfiguration(style) else { return }
            image.draw(in: centered(image.size), from: .zero, operation: .sourceOver, fraction: strength, respectFlipped: true, hints: nil)
        }
    }

    private var bar: SpaceBarView? { superview as? SpaceBarView }

    override func mouseDown(with event: NSEvent) {
        onClick?()
        bar?.pressed(self, at: event.locationInWindow)
    }

    override func mouseDragged(with event: NSEvent) { bar?.dragged(to: event.locationInWindow) }
    override func mouseUp(with event: NSEvent) { bar?.released() }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}
