import AppKit
import HushCore

// A menu item's view can hold its choices itself, so a test picks one by name the way it picks a submenu's item.
@MainActor
protocol MenuChoices: NSView {
    var choices: [String] { get }
    var chosen: String? { get }
    func choose(_ name: String)
}

// The Space menu's colors as rows of swatches, so one click picks a color the menu shows as itself.
@MainActor
final class SpaceColorPicker: NSView, MenuChoices {
    private static let side: CGFloat = 26
    private static let gap: CGFloat = 6
    private static let rowGap: CGFloat = 2
    private static let perRow = 5
    // A swatch's disc sits 3 pt inside its target, so this puts the first disc under the menu's text.
    private static let left: CGFloat = 11
    private static let top: CGFloat = 24

    private let label = NSTextField(labelWithString: "Color")
    let swatches: [SpaceSwatch]
    let chosen: String?
    var choices: [String] { swatches.map(\.name) }

    init(colors: [(name: String, hex: String)], picked: String?, onPick: @escaping (_ hex: String) -> Void) {
        chosen = picked
        swatches = colors.map { name, hex in
            let swatch = SpaceSwatch(name: name, color: SpaceColor.parse(hex) ?? .gray, picked: name == picked)
            swatch.onPress = { onPick(hex) }
            return swatch
        }
        let rows = CGFloat((colors.count + Self.perRow - 1) / Self.perRow)
        let across = CGFloat(Self.perRow)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.left * 2 + across * Self.side + (across - 1) * Self.gap,
                                 height: Self.top + rows * Self.side + (rows - 1) * Self.rowGap + 6))
        autoresizingMask = [.width]
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.sizeToFit()
        label.setFrameOrigin(NSPoint(x: Self.left + 3, y: 5))
        addSubview(label)
        for (index, swatch) in swatches.enumerated() {
            swatch.frame = NSRect(x: Self.left + CGFloat(index % Self.perRow) * (Self.side + Self.gap),
                                  y: Self.top + CGFloat(index / Self.perRow) * (Self.side + Self.rowGap), width: Self.side, height: Self.side)
            addSubview(swatch)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Color")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func choose(_ name: String) {
        swatches.first { $0.name == name }?.press()
    }
}

@MainActor
final class SpaceSwatch: NSView {
    let name: String
    let picked: Bool
    var onPress: (() -> Void)?
    private let color: NSColor
    private let check: NSImage?
    private(set) var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var area: NSTrackingArea?

    init(name: String, color: NSColor, picked: Bool) {
        self.name = name
        self.color = color
        self.picked = picked
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let ink = SpaceInk.on(red: Double(rgb.redComponent), green: Double(rgb.greenComponent), blue: Double(rgb.blueComponent))
        let style = NSImage.SymbolConfiguration(pointSize: 9, weight: .bold).applying(.init(paletteColors: [ink == .light ? .white : NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)]))
        check = picked ? NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?.withSymbolConfiguration(style) : nil
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(name)
        setAccessibilityValue(picked)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        // A menu's window is never key, and a press held from the right click still has to light the swatch under it.
        let made = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag],
                                  owner: self)
        addTrackingArea(made)
        area = made
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { released(event) }
    // A right click held open and let go over a swatch picks it, the way it picks a menu item.
    override func rightMouseUp(with event: NSEvent) { released(event) }

    private func released(_ event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { press() }
    }

    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }

    func press() {
        // A view in a menu takes the click itself, so it closes the menu the way an item's action would.
        enclosingMenuItem?.menu?.cancelTracking()
        onPress?()
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovering {
            NSColor.labelColor.withAlphaComponent(0.3).setStroke()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75))
            ring.lineWidth = 1.5
            ring.stroke()
        }
        let disc = bounds.insetBy(dx: 3, dy: 3)
        color.setFill()
        NSBezierPath(ovalIn: disc).fill()
        // Black on a dark menu and Yellow on a light one barely stand out, so a thin rim keeps every swatch's shape.
        NSColor.labelColor.withAlphaComponent(0.22).setStroke()
        let rim = NSBezierPath(ovalIn: disc.insetBy(dx: 0.5, dy: 0.5))
        rim.lineWidth = 1
        rim.stroke()
        guard let check else { return }
        let size = check.size
        check.draw(in: NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
