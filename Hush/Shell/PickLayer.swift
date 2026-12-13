import AppKit

// Boxes the part of the page under the pointer and answers the boxed part on a click, for Zap and Capture.
@MainActor
final class ElementPicker {
    private(set) weak var page: HushPage?
    let layer: PickLayer
    private var active = true
    private var probing = false
    private var waiting: NSPoint?
    // The element under the pointer first, then the ones around it, and which of them the box shows.
    private(set) var chain: [PageElement] = []
    private(set) var depth = 0
    var onPick: ((PageElement) -> Void)?

    init(page: HushPage, layer: PickLayer) {
        self.page = page
        self.layer = layer
        layer.onPoint = { [weak self] in self?.point($0) }
        layer.onPick = { [weak self] in self?.pick($0) }
        layer.onResize = { [weak self] in self?.resize(by: $0) }
    }

    // Moves come faster than the page answers, so one probe runs at a time and only the newest waiting point goes next.
    func point(_ point: NSPoint) {
        if probing {
            waiting = point
            return
        }
        guard active, let page else { return }
        probing = true
        Task { [weak self] in
            let found = await page.elementChain(at: point)
            guard let self else { return }
            probing = false
            if active { show(found) }
            if let next = waiting {
                waiting = nil
                self.point(next)
            }
        }
    }

    // A small move inside the same element keeps the size the user picked, and a move onto another element starts over.
    private func show(_ found: [PageElement]) {
        if found.first?.selector != chain.first?.selector { depth = 0 }
        chain = found
        depth = min(depth, max(chain.count - 1, 0))
        layer.show(chain.isEmpty ? nil : chain[depth].rect)
    }

    func resize(by step: Int) {
        guard active, !chain.isEmpty, layer.pointer != nil else { return }
        depth = min(max(depth + step, 0), chain.count - 1)
        layer.show(chain[depth].rect)
    }

    func pick(_ point: NSPoint) {
        guard active, let page else { return }
        Task { [weak self] in
            let found = await page.elementChain(at: point)
            guard let self, active, let base = found.first else { return }
            onPick?(base.selector == chain.first?.selector ? found[min(depth, found.count - 1)] : base)
        }
    }

    // The picked element can be gone now, so the box moves to whatever is under the pointer.
    func restart() {
        chain = []
        depth = 0
        layer.show(nil)
        if let at = layer.pointer { point(at) }
    }

    func stop() {
        active = false
        layer.stop()
    }
}

// The layer over the shown page while Zap or Capture runs. It takes every click, so the page never sees one, boxes the
// element under the pointer or the area the user drags, and holds the bar.
@MainActor
final class PickLayer: NSView {
    let bar = PickBar()
    private(set) var highlight: NSRect?
    private(set) var pointer: NSPoint?
    // The box's color, red for Zap since its clicks hide things.
    var tint = NSColor.systemRed { didSet { paint() } }
    private let dims = (0..<4).map { _ in PickMark() }
    private let areaEdge = PickMark()
    private let box = PickMark()
    // Scrolls go to the page under the layer, so the user can still reach what's below the fold.
    weak var pageView: NSView?
    var onPoint: ((NSPoint) -> Void)?
    var onPick: ((NSPoint) -> Void)?
    var onDone: (() -> Void)?
    var onStopped: (() -> Void)?
    var onResize: ((Int) -> Void)?
    // Only Capture sets it, so a press waits to see whether the user drags, and for Zap a press picks at once.
    var onArea: ((NSRect) -> Void)?
    private(set) var area: NSRect?
    private var pressed: NSPoint?

    init() {
        super.init(frame: .zero)
        isHidden = true
        bar.onDone = { [weak self] in self?.onDone?() }
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        for mark in dims + [areaEdge, box] {
            mark.isHidden = true
            addSubview(mark, positioned: .below, relativeTo: bar)
        }
        for dim in dims { dim.fill = NSColor.black.withAlphaComponent(0.25) }
        areaEdge.edgeWidth = 1
        box.edgeWidth = 2
        box.radius = 4
        paint()
        NSLayoutConstraint.activate([
            bar.centerXAnchor.constraint(equalTo: centerXAnchor),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            bar.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func start(over page: NSView) {
        pageView = page
        pointer = nil
        highlight = nil
        isHidden = false
        place()
    }

    func stop() {
        onStopped?()
        onStopped = nil
        isHidden = true
        pageView = nil
        pointer = nil
        highlight = nil
        tint = .systemRed
        onPoint = nil
        onPick = nil
        onDone = nil
        onResize = nil
        onArea = nil
        area = nil
        pressed = nil
        bar.onUndo = nil
    }

    func show(_ box: NSRect?) {
        guard box != highlight else { return }
        highlight = box
        place()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    // debug.hover lands here too, since a test can't move the real pointer.
    func point(at location: NSPoint) {
        pointer = location
        guard !bar.frame.contains(location) else { return show(nil) }
        onPoint?(location)
    }

    override func mouseMoved(with event: NSEvent) { point(at: convert(event.locationInWindow, from: nil)) }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        show(nil)
    }

    override func mouseDown(with event: NSEvent) {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        let at = convert(event.locationInWindow, from: nil)
        guard onArea != nil else {
            onPick?(at)
            return
        }
        pressed = at
        area = nil
    }

    // A hand shakes a little on a click, so the area starts only past 4 points.
    override func mouseDragged(with event: NSEvent) {
        guard let start = pressed else { return }
        let at = convert(event.locationInWindow, from: nil)
        pointer = at
        guard area != nil || hypot(at.x - start.x, at.y - start.y) >= 4 else { return }
        area = NSRect(x: min(start.x, at.x), y: min(start.y, at.y), width: abs(at.x - start.x), height: abs(at.y - start.y))
            .intersection(bounds)
        place()
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = pressed else { return }
        pressed = nil
        guard let picked = area else {
            onPick?(start)
            return
        }
        area = nil
        place()
        onArea?(picked)
    }

    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}

    override func scrollWheel(with event: NSEvent) {
        guard let page = pageView, let host = page.superview else { return }
        page.hitTest(host.convert(event.locationInWindow, from: nil))?.scrollWheel(with: event)
        if let pointer { onPoint?(pointer) }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onDone?()
        case 126: onResize?(1)
        case 125: onResize?(-1)
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { onDone?() }

    override func layout() {
        super.layout()
        place()
    }

    // debug.state reads these, so a scenario checks what the layer shows and not what it was told.
    var shownBox: NSRect? { box.isHidden ? nil : box.frame }
    var shownArea: NSRect? { areaEdge.isHidden ? nil : areaEdge.frame }

    private func paint() {
        areaEdge.edge = tint
        box.edge = tint
        box.fill = tint.withAlphaComponent(0.12)
    }

    // A drawn box redrew a layer as big as the page, 18 to 66 ms a move, so the dim and the boxes are flat views that only move.
    private func place() {
        let dragged = area.flatMap { $0.isEmpty ? nil : backingAlignedRect($0, options: .alignAllEdgesNearest) }
        for mark in dims + [areaEdge] { mark.isHidden = dragged == nil }
        if let dragged {
            dims[0].frame = NSRect(x: 0, y: 0, width: bounds.width, height: dragged.minY)
            dims[1].frame = NSRect(x: 0, y: dragged.maxY, width: bounds.width, height: bounds.height - dragged.maxY)
            dims[2].frame = NSRect(x: 0, y: dragged.minY, width: dragged.minX, height: dragged.height)
            dims[3].frame = NSRect(x: dragged.maxX, y: dragged.minY, width: bounds.width - dragged.maxX, height: dragged.height)
            areaEdge.frame = dragged
        }
        let boxed = dragged == nil ? highlight?.intersection(bounds) : nil
        box.isHidden = boxed?.isEmpty ?? true
        if let boxed, !boxed.isEmpty { box.frame = boxed }
    }
}

// One flat piece of the pick layer: a fill, an edge or both, set on its layer so nothing is drawn.
private final class PickMark: NSView {
    var fill: NSColor? { didSet { needsDisplay = true } }
    var edge: NSColor? { didSet { needsDisplay = true } }
    var edgeWidth: CGFloat = 0
    var radius: CGFloat = 0

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = fill?.cgColor
        layer?.borderColor = edge?.cgColor
        layer?.borderWidth = edgeWidth
        layer?.cornerRadius = radius
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// The pill at the bottom of the page while Zap or Capture runs: an icon, what a click does, the resize hint and its buttons.
@MainActor
final class PickBar: NSView {
    let icon = NSImageView()
    let label = NSTextField(labelWithString: "")
    let hint = NSTextField(labelWithString: "↑ ↓ to resize")
    let undo = DialogButton(title: "Undo", role: .plain, compact: true)
    let done = DialogButton(title: "Done", role: .primary, compact: true)
    var onUndo: (() -> Void)?
    var onDone: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.shadowOpacity = 0.2
        layer?.shadowRadius = 12
        layer?.shadowOffset = NSSize(width: 0, height: -4)
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        icon.contentTintColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        hint.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        // No key presses them, so Return and Escape typed for the page or the address field stay theirs.
        undo.onClick = { [weak self] in self?.onUndo?() }
        done.onClick = { [weak self] in self?.onDone?() }
        // The bar is a pill, so its buttons take the corner that sits inside it.
        for button in [undo, done] { button.cornerRadius = 12 }
        let stack = NSStackView(views: [icon, label, hint, undo, done])
        stack.spacing = 6
        stack.setCustomSpacing(10, after: label)
        stack.setCustomSpacing(14, after: hint)
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: 36),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // A nil undo hides the button, since only Zap can take a pick back.
    func show(symbol: String, text: String, tip: String, undo canUndo: Bool?, done title: String) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        label.stringValue = text
        label.toolTip = tip
        undo.isHidden = canUndo == nil
        undo.isEnabled = canUndo ?? false
        done.title = title
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 18, yRadius: 18)
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        NSColor.labelColor.withAlphaComponent(0.12).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
}
