import AppKit

// Marks the page Claude acts in for an Ask Claude chat: a clay glow inside the page's edge and a pill that says how the user takes it back.
@MainActor
final class DriveOverlay: NSView {
    struct Look: Equatable {
        let title: String
        let detail: String
        let button: String
    }

    static let inset: CGFloat = 16
    static let glow: CGFloat = 14
    let pill = DrivePill()
    private(set) var look: Look?
    private(set) var glowDraws = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        addSubview(pill)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ next: Look, press: @escaping () -> Void) {
        pill.button.onClick = press
        guard next != look else { return }
        look = next
        pill.show(next)
        needsLayout = true
    }

    // The glow sits over the page, so only the pill takes a click and the rest goes through to the page.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), hit.isDescendant(of: pill) else { return nil }
        return hit
    }

    override func layout() {
        super.layout()
        let width = min(pill.fitting, max(bounds.width - Self.inset * 2, 0))
        pill.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: isFlipped ? bounds.height - Self.inset - DrivePill.height : Self.inset,
                            width: width, height: DrivePill.height)
    }

    var edge: NSColor { ClaudeMark.clay }

    override var wantsUpdateLayer: Bool { true }

    // A blur over the whole page on every frame of a resize stutters, so the glow is drawn once small and the layer stretches only its middle.
    override func updateLayer() {
        guard let layer else { return }
        let scale = window?.backingScaleFactor ?? 2
        let corner = Self.glow * 2 + 2
        let side = corner * 2 + 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(side * scale), pixelsHigh: Int(side * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return }
        rep.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        drawGlow(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        layer.contents = rep.cgImage
        layer.contentsScale = scale
        layer.contentsGravity = .resize
        layer.contentsCenter = CGRect(x: corner / side, y: corner / side, width: 2 / side, height: 2 / side)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    // The page card clips its children, so the glow is a shadow cast inward from a fill that rings the card.
    private func drawGlow(in bounds: NSRect) {
        glowDraws += 1
        let line = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 9.25, yRadius: 9.25)
        NSGraphicsContext.saveGraphicsState()
        line.addClip()
        let around = NSBezierPath(rect: bounds.insetBy(dx: -Self.glow * 2, dy: -Self.glow * 2))
        around.append(NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).reversed)
        let shadow = NSShadow()
        shadow.shadowColor = edge.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = Self.glow
        shadow.shadowOffset = .zero
        shadow.set()
        edge.setFill()
        around.fill()
        NSGraphicsContext.restoreGraphicsState()
        line.lineWidth = 1.5
        edge.setStroke()
        line.stroke()
    }
}

enum ClaudeMark {
    // Claude's own clay, so a mark of Claude's never reads as the Space's color or the system accent.
    static let clay = NSColor(srgbRed: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255, alpha: 1)
}

@MainActor
final class DrivePill: NSView {
    static let height: CGFloat = 46
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    let button = DialogButton(title: "", role: .primary, compact: true)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowOpacity = 0.2
        layer?.shadowRadius = 12
        layer?.shadowOffset = NSSize(width: 0, height: -4)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        for label in [title, detail] {
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // A label's intrinsic width leaves out the cell's 2 pt on each side, so the cell's own size is the one the text fits in.
    private func fit(_ label: NSTextField) -> NSSize {
        let size = label.cell?.cellSize ?? label.intrinsicContentSize
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    var fitting: CGFloat {
        ceil(14 + max(fit(title).width, fit(detail).width) + 12 + button.intrinsicContentSize.width + 8)
    }

    func show(_ look: DriveOverlay.Look) {
        title.stringValue = look.title
        title.toolTip = look.title
        detail.stringValue = look.detail
        button.title = look.button
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let size = button.intrinsicContentSize
        button.frame = NSRect(x: bounds.width - size.width - 8, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
        let width = max(button.frame.minX - 12 - 14, 0)
        let top = fit(title).height
        let bottom = fit(detail).height
        let gap: CGFloat = 1
        let low = ((bounds.height - top - gap - bottom) / 2).rounded()
        detail.frame = NSRect(x: 14, y: low, width: width, height: bottom)
        title.frame = NSRect(x: 14, y: low + bottom + gap, width: width, height: top)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 14, yRadius: 14)
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        shape.lineWidth = 0.5
        NSColor.labelColor.withAlphaComponent(0.12).setStroke()
        shape.stroke()
    }
}
