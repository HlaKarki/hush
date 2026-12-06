import AppKit

// A card that floats over the page: the window's color, a hairline border and a soft shadow, all on the layer so a capture draws them.
@MainActor
class RaisedCard: NSView {
    struct Shadow {
        let opacity: Float
        let radius: CGFloat
        let drop: CGFloat

        static let small = Shadow(opacity: 0.2, radius: 12, drop: 4)
        static let none = Shadow(opacity: 0, radius: 0, drop: 0)
        static let large = Shadow(opacity: 0.3, radius: 24, drop: 8)
    }

    init(radius: CGFloat, shadow: Shadow = .small) {
        super.init(frame: .zero)
        Self.raise(self, radius: radius, shadow: shadow)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // A card that has its own base class sets itself up here and paints from updateLayer with paint.
    static func raise(_ view: NSView, radius: CGFloat, shadow: Shadow = .small) {
        view.wantsLayer = true
        view.layer?.cornerRadius = radius
        view.layer?.borderWidth = 0.5
        view.layer?.shadowOpacity = shadow.opacity
        view.layer?.shadowRadius = shadow.radius
        view.layer?.shadowOffset = NSSize(width: 0, height: -shadow.drop)
    }

    static func paint(_ view: NSView, fill: NSColor = .windowBackgroundColor) {
        view.layer?.backgroundColor = fill.cgColor
        view.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { Self.paint(self) }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
