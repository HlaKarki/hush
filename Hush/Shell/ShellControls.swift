import AppKit

extension NSImage {
    // One shared symbol, so a row with no icon keeps the image it has instead of drawing a new one on every update.
    static let globe = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
}

// A row cut off at a scroll view's edge would look broken, so two strips of the owner's color hide it as it slides under.
@MainActor
final class ScrollFades {
    let top = EdgeFade(edge: .top)
    let bottom = EdgeFade(edge: .bottom)
    var strips: [NSView] { [top, bottom] }

    var color: () -> NSColor {
        get { top.color }
        set { top.color = newValue; bottom.color = newValue }
    }

    func isOver(_ scroll: NSScrollView) -> Bool { scroll.scrollerIsOver(strips) }

    // A strip shows once more than `threshold` of the document runs past its edge. `offset` moves the top strip down, for rows that slide under a band.
    func place(in scroll: NSScrollView, documentHeight: CGFloat, offset: CGFloat = 0, inset: CGFloat = 0, threshold: CGFloat = 0) {
        let clip = scroll.contentView.bounds
        let h = EdgeFade.height
        scroll.keepUnderScroller(strips)
        let width = scroll.bounds.width - 2 * inset
        let near = NSRect(x: inset, y: offset, width: width, height: h)
        let far = NSRect(x: inset, y: scroll.bounds.height - h, width: width, height: h)
        top.frame = scroll.isFlipped ? near : far
        bottom.frame = scroll.isFlipped ? far : near
        let strength = { (past: CGFloat) in past < threshold ? 0 : past / h }
        top.show(strength(clip.minY))
        bottom.show(strength(documentHeight - clip.maxY))
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

extension NSWindow.ButtonType {
    static let traffic: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
}

extension FirstClickButton {
    // The image initializer measures each button to fit, about 0.8 ms each at launch, so a button made at launch passes `measured: false` and layout frames it.
    static func icon(_ symbol: String, _ label: String, tip: String? = nil, point: CGFloat? = nil, weight: NSFont.Weight = .regular,
                     bezel: NSButton.BezelStyle = .regularSquare, target: AnyObject? = nil, action: Selector? = nil,
                     measured: Bool = true) -> FirstClickButton {
        let button: FirstClickButton
        if measured {
            button = FirstClickButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(), target: target, action: action)
        } else {
            button = FirstClickButton(frame: .zero)
            button.title = ""
            button.imagePosition = .imageOnly
            button.target = target
            button.action = action
        }
        button.bezelStyle = bezel
        return button.bare(symbol, label, tip: tip, point: point, weight: weight)
    }

    // An icon with no border that lights a fill under the pointer. The label is its accessibility name and, with no tip, its tooltip.
    @discardableResult
    func bare(_ symbol: String, _ label: String, tip: String? = nil, point: CGFloat? = nil, weight: NSFont.Weight = .regular) -> Self {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        self.image = point.flatMap { image?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: $0, weight: weight)) } ?? image
        isBordered = false
        hoverFill = true
        contentTintColor = .secondaryLabelColor
        toolTip = tip ?? label
        return self
    }
}

// The bar's rows and buttons run on a click, so each lights a fill under the pointer like the sidebar's.
@MainActor
class HoverView: NSView {
    private(set) var hovered = false { didSet { if hovered != oldValue { hoverChanged() } } }

    class var trackingActive: NSTrackingArea.Options { .activeInKeyWindow }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, Self.trackingActive, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func hoverChanged() { needsDisplay = true }

    override func mouseEntered(with event: NSEvent) { pointer(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { hovered = false }

    // A hidden view gets no exit, so it lets go here or it would come back lit.
    override func viewDidHide() {
        super.viewDidHide()
        hovered = false
    }

    func pointer(_ inWindow: NSPoint) {
        hovered = !isHiddenOrHasHiddenAncestor && bounds.contains(convert(inWindow, from: nil))
    }

    func clearHover() { hovered = false }
}

enum RowFill: String {
    case selected, hover

    @MainActor func color(in view: NSView) -> CGColor {
        guard self == .selected else { return NSColor.labelColor.withAlphaComponent(0.06).cgColor }
        guard let tint = CommandPanel.enclosing(view)?.spaceTint else { return NSColor.labelColor.withAlphaComponent(0.12).cgColor }
        return SpaceColor.mark(tint, in: view.effectiveAppearance).withAlphaComponent(CommandPanel.pickAlpha).cgColor
    }
}

// The layer draws the dot, so it follows the appearance and needs no drawing code.
@MainActor
final class Dot: NSView {
    var color: NSColor? {
        didSet {
            isHidden = color == nil
            needsDisplay = true
        }
    }
    var ring: (() -> NSColor)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layer?.cornerRadius = newSize.width / 2
    }

    override func updateLayer() {
        layer?.backgroundColor = color?.cgColor
        let ring = ring?()
        layer?.borderWidth = ring == nil ? 0 : 1.5
        layer?.borderColor = ring?.cgColor
    }
}

// The symbol's own repeating effect animates the icon, so a spinning row runs no timer.
final class StatusIcon: NSImageView {
    // The icon sits inside buttons and rows, so clicks pass to them.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var spins = false {
        didSet {
            guard spins != oldValue else { return }
            if spins { addSymbolEffect(.variableColor.iterative, options: .repeating) } else { removeAllSymbolEffects() }
        }
    }

    // The spinner stops before the swap and starts after it, so neither effect cuts the other's frames.
    // The user never saw the old symbol of an icon off screen, so that icon takes the new one outright.
    func show(_ next: NSImage?, spins: Bool, name: String, swaps: Bool = true) {
        if !spins { self.spins = false }
        if image !== next {
            // A leased task panel claims it is ordered in while it sits hidden, so its real state decides.
            let seen = swaps && ((window as? AgentPanel)?.reallyVisible ?? window?.isVisible) == true && !isHiddenOrHasHiddenAncestor
            if let next, image != nil, seen { Motion.swap(self, to: next, name: name) } else { image = next }
        }
        self.spins = spins
    }
}

class FirstClickButton: NSButton {
    var menuProvider: (() -> NSMenu?)?
    // A bare icon shows nothing under the pointer, so it lights a rounded fill there and darkens it while pressed.
    var hoverFill = false { didSet { updateTrackingAreas() } }
    // A button with words reads as a button only with a fill behind it, so that one keeps a faint fill at rest.
    var restFill = false { didSet { needsDisplay = true } }
    static let restAlpha: CGFloat = 0.06
    private(set) var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var area: NSTrackingArea?
    var lit: Bool { hoverFill && isEnabled && (hovering || isHighlighted) }

    // An action gets no event, so the press keeps its click count for it.
    private(set) var clicks = 1

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() ?? super.menu(for: event) }

    override func mouseDown(with event: NSEvent) {
        clicks = event.clickCount
        super.mouseDown(with: event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = nil
        guard hoverFill else { return }
        let made = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(made)
        area = made
    }

    override func mouseEntered(with event: NSEvent) { pointer(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { hovering = false }

    // A hidden button gets no exit, so it lets go here or it would come back lit.
    override func viewDidHide() {
        super.viewDidHide()
        hovering = false
    }

    func pointer(_ inWindow: NSPoint) {
        hovering = hoverFill && bounds.contains(convert(inWindow, from: nil))
    }

    override func draw(_ dirtyRect: NSRect) {
        if lit || restFill {
            let alpha = !lit ? Self.restAlpha : isHighlighted ? 0.14 : restFill ? 0.1 : 0.08
            NSColor.labelColor.withAlphaComponent(alpha).setFill()
            let radius: CGFloat = restFill ? 8 : 6
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        super.draw(dirtyRect)
    }
}

// Arc runs a long tab title to the row's edge and fades it out, so more of it shows than an ellipsis leaves.
final class FadingLabel: NSTextField {
    private static let fade: CGFloat = 20
    private var mask: (width: Int, image: CGImage)?

    var fades: Bool { !isEditable && bounds.width > Self.fade && (cell?.cellSize.width ?? 0) > bounds.width + 0.5 }

    override func draw(_ dirtyRect: NSRect) {
        guard fades, let context = NSGraphicsContext.current?.cgContext, let image = maskImage() else { return super.draw(dirtyRect) }
        context.saveGState()
        context.clip(to: bounds, mask: image)
        super.draw(dirtyRect)
        context.restoreGState()
    }

    // The mask only varies across, so one pixel per point stretched over the height is enough.
    private func maskImage() -> CGImage? {
        let width = Int(bounds.width.rounded(.up))
        if let mask, mask.width == width { return mask.image }
        let ramp = Double(Self.fade)
        let bytes = (0..<width).map { x in UInt8(255 * min(1, Double(width - x - 1) / ramp)) }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: 1, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        mask = (width, image)
        return image
    }
}

extension NSScrollView {
    // A fade laid over the whole edge would dim the ends of the scrollbar, so each one belongs over the clip and under the bar.
    func scrollerIsOver(_ fades: [NSView]) -> Bool {
        let order = subviews
        guard let clip = order.firstIndex(of: contentView), let bar = verticalScroller.flatMap({ order.firstIndex(of: $0) }) else { return false }
        return fades.allSatisfy { fade in order.firstIndex(of: fade).map { clip < $0 && $0 < bar } == true }
    }

    // The scroll view owns its subviews' order, so the fades go back under the bar whenever it has moved them.
    func keepUnderScroller(_ fades: [NSView]) {
        guard !scrollerIsOver(fades) else { return }
        for fade in fades { addSubview(fade, positioned: .below, relativeTo: verticalScroller) }
    }
}

// A mask would render the whole list offscreen on every scroll frame, so the rows slide under a strip of the shell's own color.
@MainActor
final class EdgeFade: NSView {
    static let height: CGFloat = 12
    enum Edge { case top, bottom }
    let edge: Edge
    var color: () -> NSColor = { .windowBackgroundColor } { didSet { needsDisplay = true } }

    init(edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
        isHidden = true
        // The gradient fills the clip's whole width, so an unclipped 12 pt strip held a layer up to the window's size, about 33 MB.
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // The strength is how far past this edge the rows go, over the fade's height, so the fade eases in with the scroll itself.
    func show(_ strength: CGFloat) {
        let alpha = min(max(strength, 0), 1)
        if alphaValue != alpha { alphaValue = alpha }
        isHidden = alpha == 0
    }

    override func draw(_ dirtyRect: NSRect) {
        let solid = color()
        let top = NSPoint(x: 0, y: bounds.maxY)
        NSGradient(starting: solid, ending: solid.withAlphaComponent(0))?
            .draw(from: edge == .top ? top : .zero, to: edge == .top ? .zero : top, options: [])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

final class ClosureItem: NSMenuItem {
    private let run: () -> Void

    // A menu draws an item with no action dim, so an item with nothing to do stays in place and can't run.
    init(_ title: String, dim: Bool = false, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: dim ? nil : #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { run() }
}
