import AppKit
import HushCore

// Hush's own icons for a Space, as tiles in the icon dialog. One click picks.
@MainActor
final class SpaceIconGrid: NSView {
    private static let rowHeight: CGFloat = 36
    let tiles: [SpaceIconTile]
    let picked: String?
    var onPick: ((String) -> Void)?
    // The keyboard stays in the field under the grid, so the arrow keys' tile is drawn here and never focused.
    var highlighted: Int? {
        didSet { for (index, tile) in tiles.enumerated() { tile.highlighted = index == highlighted } }
    }

    init(tint: NSColor, picked: String?) {
        self.picked = picked
        tiles = SpaceIcon.glyphs.map { SpaceIconTile($0, tint: tint, picked: $0.id == picked) }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        for tile in tiles {
            tile.onClick = { [weak self] in self?.onPick?(tile.glyph.id) }
            addSubview(tile)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Hush icons")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: CGFloat(tiles.count / SpaceIcon.columns) * Self.rowHeight)
    }

    override func layout() {
        super.layout()
        let width = bounds.width / CGFloat(SpaceIcon.columns)
        for (index, tile) in tiles.enumerated() {
            tile.frame = NSRect(x: CGFloat(index % SpaceIcon.columns) * width, y: CGFloat(index / SpaceIcon.columns) * Self.rowHeight,
                                width: width, height: Self.rowHeight)
        }
    }

    func pointer(_ inWindow: NSPoint) { tiles.forEach { $0.pointer(inWindow) } }
}

@MainActor
final class SpaceIconTile: HoverView {
    private static let box: CGFloat = 32
    let glyph: SpaceIcon.Glyph
    let picked: Bool
    private let tint: NSColor
    private let symbol: NSImage?
    var highlighted = false { didSet { if highlighted != oldValue { needsDisplay = true } } }
    var onClick: (() -> Void)?
    var drawn: Bool { symbol != nil }
    var lit: Bool { hovered || highlighted }

    init(_ glyph: SpaceIcon.Glyph, tint: NSColor, picked: Bool) {
        self.glyph = glyph
        self.tint = tint
        self.picked = picked
        symbol = glyph.filled?.image
        super.init(frame: .zero)
        toolTip = glyph.label
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(glyph.label)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {}

    // The pick runs on the way up and only under the pointer, so dragging off the tile backs out.
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSRect(x: bounds.midX - Self.box / 2, y: bounds.midY - Self.box / 2, width: Self.box, height: Self.box)
        let shape = NSBezierPath(roundedRect: box.insetBy(dx: 0.75, dy: 0.75), xRadius: 8, yRadius: 8)
        let tint = SpaceColor.mark(self.tint, in: effectiveAppearance)
        if lit {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            shape.fill()
        }
        if picked {
            tint.withAlphaComponent(0.14).setFill()
            shape.fill()
            tint.setStroke()
            shape.lineWidth = 1.5
            shape.stroke()
        }
        let color = lit || picked ? tint : NSColor.secondaryLabelColor
        let style = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular).applying(.init(paletteColors: [color]))
        guard let image = symbol?.withSymbolConfiguration(style) else { return }
        let size = image.size
        image.draw(in: NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

extension SpaceIcon.Glyph {
    // Most of the symbols have a filled form, and the few that don't keep the one they have.
    var filled: (name: String, image: NSImage)? {
        for name in [symbol + ".fill", symbol] {
            if let image = NSImage(systemSymbolName: name, accessibilityDescription: label) { return (name, image) }
        }
        return nil
    }
}
