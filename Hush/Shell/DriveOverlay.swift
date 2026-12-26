import AppKit

// Marks the tab an Ask Claude chat acts in: a clay glow inside the page's edge while Claude has it, a shield that keeps the user's
// clicks and keys off the page, and a pill that says who has the tab and hands it over.
@MainActor
final class DriveOverlay: NSView {
    enum Look: Equatable {
        case working
        case yours(waiting: Bool)
        case asking(String)

        var glows: Bool { if case .yours = self { false } else { true } }

        // The user clicks the outlined control in the page to say yes, so an ask holds back only their keyboard.
        var cover: ClaudeCover {
            switch self {
            case .working: .all
            case .asking: .keys
            case .yours: .none
            }
        }
    }

    static let inset: CGFloat = 16
    static let glow: CGFloat = 14
    let pill = DrivePill()
    let shield = ClaudeShield(frame: .zero)
    private(set) var glowDraws = 0
    var look: Look? { pill.look }
    // The control an ask waits on, in this view's own points.
    var asked: NSRect? { didSet { if asked != oldValue { needsLayout = true } } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        // The size bar and the margin around its frame stay the user's, so the stage gives the shield only the page's own frame.
        shield.autoresizingMask = []
        addSubview(shield)
        addSubview(pill)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ next: Look) {
        guard next != look else { return }
        if next.glows != look?.glows { needsDisplay = true }
        pill.show(next)
        needsLayout = true
    }

    // The glow sits over the page, so only the pill and the shield take a click and the rest goes through to the page.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), hit !== self else { return nil }
        return hit
    }

    override func layout() {
        super.layout()
        let width = pill.width(in: bounds.width - Self.inset * 2)
        let low = NSRect(x: ((bounds.width - width) / 2).rounded(), y: Self.inset, width: width, height: DrivePill.height)
        let high = low.offsetBy(dx: 0, dy: bounds.height - Self.inset * 2 - DrivePill.height)
        // The user says yes by clicking the control itself, so the pill moves up when it would cover it.
        let covers = asked.map { $0.intersects(low) && !$0.intersects(high) } ?? false
        pill.frame = covers ? high : low
    }

    var edge: NSColor { ClaudeMark.clay }

    override var wantsUpdateLayer: Bool { true }

    // A blur over the whole page on every frame of a resize stutters, so the glow is drawn once small and the layer stretches only its middle.
    override func updateLayer() {
        guard let layer else { return }
        guard look?.glows == true else {
            layer.contents = nil
            return
        }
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
    private struct Words {
        let title: String
        let detail: String
        let button: String
    }

    static let height: CGFloat = 46
    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let detailFont = NSFont.systemFont(ofSize: 11)
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    let button = DialogButton(title: "", role: .plain, compact: true)
    let stop = DialogButton(title: "Stop", role: .plain, compact: true)
    private(set) var look: DriveOverlay.Look?
    private let hints = ClaudeHint()
    var hinted: Bool { hints.tried != nil }
    // The last thing VoiceOver was given to speak.
    private(set) var said: String?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowOpacity = 0.2
        layer?.shadowRadius = 12
        layer?.shadowOffset = NSSize(width: 0, height: -4)
        title.font = Self.titleFont
        detail.font = Self.detailFont
        detail.textColor = .secondaryLabelColor
        for label in [title, detail] {
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        addSubview(stop)
        addSubview(button)
        hints.onChange = { [weak self] shown in
            guard let self else { return }
            paint()
            if shown { say([title.stringValue, detail.stringValue]) }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func hint(_ what: String) -> Bool { look == .working && hints.show(what) }

    func show(_ next: DriveOverlay.Look) {
        let was = look
        look = next
        hints.end()
        paint()
        tell(from: was)
    }

    // Only the pill's words show who has the tab and what Claude asks, so VoiceOver speaks them when they change.
    private func tell(from was: DriveOverlay.Look?) {
        switch (was, look) {
        case (.yours?, .yours(let waiting)?): if waiting { say(["Claude is waiting for this tab"]) }
        case (_, .yours(let waiting)?): say([title.stringValue] + (waiting ? [detail.stringValue] : []))
        case (_, .asking?): say(["Claude needs you", title.stringValue, detail.stringValue])
        case (_, .working?): say([title.stringValue])
        case (_, nil): break
        }
    }

    private func say(_ lines: [String]) { said = speak(lines) }

    private static func words(_ look: DriveOverlay.Look, hinted: Bool = false) -> Words {
        switch look {
        case .working: Words(title: hinted ? "Claude has this tab" : "Claude is working in this tab", detail: ClaudeHint.line, button: "Take over")
        case .yours(let waiting):
            Words(title: "You have this tab", detail: waiting ? "Claude is waiting for it" : "Hand it back when you're done", button: "Hand back")
        case .asking(let summary): Words(title: summary, detail: "Click the outlined control in the page to do it.", button: "Reject")
        }
    }

    private func paint() {
        guard let look else { return }
        let words = Self.words(look, hinted: hinted)
        title.stringValue = words.title
        title.toolTip = words.title
        detail.stringValue = words.detail
        if button.title != words.button { button.title = words.button }
        // A narrow pane leaves the pill nothing but its button, so that button's tooltip carries the ask.
        let tip = asks ? "Claude wants your OK: \(words.title)\n\(words.detail)" : MenuCommands.tip(words.button, #selector(AppController.toggleLend(_:)))
        if button.toolTip != tip { button.toolTip = tip }
        let role: DialogPanel.Role = look == .working && !hinted ? .plain : .primary
        if button.role != role { button.role = role }
        button.solid = look == .yours(waiting: true) ? .systemOrange : nil
        needsLayout = true
    }

    // A label's intrinsic width leaves out the cell's 2 pt on each side, so the cell's own size is the one the text fits in.
    private static func fit(_ label: NSTextField) -> NSSize {
        let size = label.cell?.cellSize ?? label.intrinsicContentSize
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    // The widest of every state but an ask, so Take over becomes Hand back under the pointer and nothing in the pill moves.
    private static let steady: (text: CGFloat, button: CGFloat) = {
        let states = [words(.working), words(.working, hinted: true), words(.yours(waiting: false)), words(.yours(waiting: true))]
        let texts = states.flatMap { [($0.title, titleFont), ($0.detail, detailFont)] }.map { text, font in
            let label = NSTextField(labelWithString: text)
            label.font = font
            return fit(label).width
        }
        let buttons = states.map { DialogButton(title: $0.button, role: .primary, compact: true).intrinsicContentSize.width }
        return (texts.max() ?? 0, buttons.max() ?? 0)
    }()

    private var room: (text: CGFloat, button: CGFloat) {
        guard case .asking = look else { return Self.steady }
        return (max(Self.fit(title).width, Self.fit(detail).width), button.intrinsicContentSize.width)
    }

    var asks: Bool { if case .asking = look { true } else { false } }
    private var stopRoom: CGFloat { stop.isHidden ? 0 : stop.intrinsicContentSize.width + 4 }

    // In a narrow pane Stop gives way first, since the chat's panel has one too, then the words are cut and at last leave.
    func width(in most: CGFloat) -> CGFloat {
        stop.isHidden = asks
        let bare = 14 + 12 + room.button + 8
        if bare + room.text + stopRoom > most { stop.isHidden = true }
        let text = min(room.text, most - bare - stopRoom)
        for label in [title, detail] { label.isHidden = text < 40 }
        return ceil(text < 40 ? 8 + room.button + 8 : bare + text + stopRoom)
    }

    override func layout() {
        super.layout()
        let height = button.intrinsicContentSize.height
        let y = ((bounds.height - height) / 2).rounded()
        button.frame = NSRect(x: bounds.width - room.button - 8, y: y, width: room.button, height: height)
        stop.frame = NSRect(x: button.frame.minX - stopRoom, y: y, width: stop.intrinsicContentSize.width, height: height)
        let width = max(button.frame.minX - stopRoom - 12 - 14, 0)
        let top = Self.fit(title).height
        let bottom = Self.fit(detail).height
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
