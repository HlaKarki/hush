import AppKit
import HushCore

// Dia's toolbar over the page: the sidebar button, the page's buttons, the address with its badges, the extension icons and Ask Claude.
@MainActor
final class ToolbarView: NSView {
    static let height = ToolbarLayout.height
    // macOS draws the traffic lights up to 69 pt into the window and the toolbar starts 8 pt in, so this puts the first button 11 pt past them.
    private static let lightsRoom: CGFloat = 68
    private static let storeHeight: CGFloat = 20

    var onHistoryMenu: ((_ forward: Bool) -> NSMenu?)?
    // The Ask Claude dot's ring paints the shell's color, so the shell hands it over.
    var backdrop: () -> NSColor = { .windowBackgroundColor }

    let toggle = ToolbarView.button("sidebar.left", "Hide Sidebar", #selector(AppController.hideOrShowSidebar(_:)))
    let back = ToolbarView.button("chevron.left", "Back", #selector(AppController.goBack(_:)))
    let forward = ToolbarView.button("chevron.right", "Forward", #selector(AppController.goForward(_:)))
    let reload = ToolbarView.button("arrow.clockwise", "Reload", #selector(AppController.reloadPage(_:)))
    let ask = ToolbarView.button("text.bubble", "Ask Claude", #selector(AppController.toggleAskPanel(_:)))
    // A button can't run a symbol effect, so the Ask Claude button's icon is an image view inside it.
    let askIcon = StatusIcon()
    let askDot = Dot()
    private(set) var askWaiting = false
    let pill = PillView()
    let loadGlow = LoadGlow()
    let extensionBar = ExtensionBar()
    let field: AddressField
    let zoomBadge = FirstClickButton(title: "", target: nil, action: #selector(AppController.actualSize(_:)))
    let store = FirstClickButton(title: "", target: nil, action: #selector(AppController.addStoreExtension(_:)))
    private(set) var storeShown: StoreLine?
    private var storeWidth: CGFloat = 0
    let insecure = InsecureBadge()
    let title = PassLabel(labelWithString: "")
    private(set) var titleShown: String?
    private var pageTitle: String?
    private var pillArea: NSTrackingArea?
    private var hovering = false { didSet { fillPill() } }
    private var editing = false {
        didSet {
            fillPill()
            needsLayout = true
        }
    }

    // The traffic lights sit over the toolbar's left end while the sidebar is hidden, so the buttons start past them.
    var sidebarShown = true {
        didSet {
            guard sidebarShown != oldValue else { return }
            toggle.toolTip = MenuCommands.tip(sidebarShown ? "Hide Sidebar" : "Show Sidebar", #selector(AppController.hideOrShowSidebar(_:)))
        }
    }

    // The share of the traffic lights' room the buttons keep clear, which glides while the sidebar moves in or out.
    var lights: CGFloat = 0 {
        didSet { if lights != oldValue { needsLayout = true } }
    }

    init(addressField: AddressField) {
        field = addressField
        super.init(frame: .zero)
        for view in [toggle, back, forward, reload, pill, extensionBar, ask, askDot] as [NSView] { addSubview(view) }
        ask.image = nil
        ask.setAccessibilityLabel("Ask Claude")
        askIcon.imageScaling = .scaleNone
        askIcon.contentTintColor = .secondaryLabelColor
        askIcon.image = Self.askIdle
        ask.addSubview(askIcon)
        askDot.ring = { [weak self] in self?.backdrop() ?? .windowBackgroundColor }
        extensionBar.isHidden = true
        pill.filled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.translatesAutoresizingMaskIntoConstraints = true
        field.rest()
        field.onEditing = { [weak self] in self?.editing = $0 }
        // The address draws over the glow, so the glow goes in first.
        pill.addSubview(loadGlow)
        pill.addSubview(field)
        pill.field = field
        title.lineBreakMode = .byTruncatingTail
        title.isHidden = true
        pill.addSubview(title)
        zoomBadge.bezelStyle = .inline
        zoomBadge.controlSize = .small
        zoomBadge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        zoomBadge.toolTip = MenuCommands.tip("Actual Size", #selector(AppController.actualSize(_:)))
        zoomBadge.isHidden = true
        pill.addSubview(zoomBadge)
        store.isBordered = false
        store.bezelStyle = .regularSquare
        store.imagePosition = .imageLeading
        store.font = .systemFont(ofSize: 11, weight: .medium)
        store.contentTintColor = .labelColor
        store.restFill = true
        store.hoverFill = true
        store.isHidden = true
        pill.addSubview(store)
        pill.addSubview(insecure)
        back.menuProvider = { [weak self] in self?.onHistoryMenu?(false) }
        forward.menuProvider = { [weak self] in self?.onHistoryMenu?(true) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    // Dia's address reads as plain text until the pointer or the caret is in it, so the pill only fills then.
    var pillShown: Bool { pill.filled }
    private func fillPill() { pill.filled = hovering || editing }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pillArea { removeTrackingArea(pillArea) }
        let area = NSTrackingArea(rect: pill.frame, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
        addTrackingArea(area)
        pillArea = area
    }

    override func mouseEntered(with event: NSEvent) { pointer(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { hovering = false }

    func pointer(_ inWindow: NSPoint) {
        hovering = !isHiddenOrHasHiddenAncestor && pill.frame.contains(convert(inWindow, from: nil))
    }

    // A hidden toolbar gets no exit, so it lets go here or the pill would come back filled.
    override func viewDidHide() {
        super.viewDidHide()
        hovering = false
    }

    // Dia's address reads "site / title", and the title goes while the user edits so only the address is there to change.
    func showTitle(_ text: String?) {
        pageTitle = text
        needsLayout = true
    }

    private func titleText(_ text: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let font = field.font ?? .systemFont(ofSize: 13)
        let made = NSMutableAttributedString(string: "/ ", attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor,
                                                                     .paragraphStyle: style])
        made.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor,
                                                                  .paragraphStyle: style]))
        return made
    }

    // The bubble's dots type while a chat runs, and the orange dot says a chat or task needs the user.
    func showAsk(spins: Bool, waiting: Bool, tip: String) {
        askIcon.show(spins ? Self.askWorking : Self.askIdle, spins: spins, name: "askButton")
        if ask.toolTip != tip { ask.toolTip = tip }
        let came = !askWaiting && waiting
        askWaiting = waiting
        askDot.color = waiting ? .systemOrange : nil
        if came { Motion.enter(askDot, name: "askButton.dot", scale: 0.5, duration: 0.15) }
    }

    private static let askIdle = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: "Ask Claude")
    // Only the dots inside this bubble take the variable color effect, since text.bubble has no layers for it.
    private static let askWorking = NSImage(systemSymbolName: "ellipsis.bubble", accessibilityDescription: "Claude is working")

    // An offer that can't act stays in place and dims, and the button keeps the width of its widest title, so the address keeps its width while an extension is added.
    func showStore(_ next: StoreLine?) {
        guard next?.state != storeShown?.state || next?.title != storeShown?.title else { return }
        let wasPrivate = storeShown?.state == .privateWindow
        storeShown = next
        store.isHidden = next == nil
        if let next {
            store.image = NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: next.title)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
            if storeWidth == 0 || wasPrivate != (next.state == .privateWindow) { measureStore(for: next.state) }
            store.title = next.title
            store.isEnabled = next.state.acts
            store.toolTip = next.state.acts ? MenuCommands.tip(next.state.tip, #selector(AppController.addStoreExtension(_:))) : next.state.tip
        }
        needsLayout = true
    }

    private func measureStore(for state: StoreOffer.State) {
        let titles = state == .privateWindow ? [state.title]
            : StoreOffer.State.allCases.filter { $0 != .privateWindow }.map(\.title) + ["Adding 100%", "Adding 99.9 MB"]
        let kept = store.title
        store.imagePosition = .imageLeading
        storeWidth = titles.map { title in
            store.title = title
            return ceil(store.intrinsicContentSize.width)
        }.max() ?? 0
        store.title = kept
    }

    func showInsecure(_ shown: Bool) {
        guard insecure.isHidden == shown else { return }
        insecure.isHidden = !shown
        needsLayout = true
    }

    func showZoom(_ percent: Int?) {
        zoomBadge.isHidden = percent == nil
        zoomBadge.title = percent.map { "\($0)%" } ?? ""
        needsLayout = true
    }

    func showExtensions(_ actions: [ExtensionAction]) {
        extensionBar.update(actions)
        needsLayout = true
    }

    func showStop(_ stop: Bool) {
        guard (reload.action == #selector(AppController.stopLoading(_:))) != stop else { return }
        let label = stop ? "Stop" : "Reload"
        reload.image = NSImage(systemSymbolName: stop ? "xmark" : "arrow.clockwise", accessibilityDescription: label)
        let action = stop ? #selector(AppController.stopLoading(_:)) : #selector(AppController.reloadPage(_:))
        reload.toolTip = MenuCommands.tip(label, action)
        reload.action = action
    }

    override func layout() {
        super.layout()
        let size = { (view: NSView) -> CGSize? in view.isHidden ? nil : view.intrinsicContentSize }
        let marker = insecure.isHidden ? nil
            : ToolbarLayout.Marker(full: insecure.fullWidth, compact: InsecureBadge.lockWidth, height: InsecureBadge.height)
        store.imagePosition = .imageLeading
        let offer = store.isHidden ? nil
            : ToolbarLayout.Marker(full: max(storeWidth, ceil(store.intrinsicContentSize.width)) + 12, compact: Self.storeHeight + 2, height: Self.storeHeight)
        let after = editing || field.stringValue.isEmpty ? nil : pageTitle
        let host = after.map { _ in
            ceil((field.stringValue as NSString).size(withAttributes: [.font: field.font ?? .systemFont(ofSize: 13)]).width)
        }
        let placed = ToolbarLayout(width: bounds.width, lead: (Self.lightsRoom * lights).rounded(), extensions: extensionBar.wanted,
                                   extensionsFloor: ExtensionBar.floor, insecure: marker,
                                   zoom: size(zoomBadge), store: offer, fieldHeight: field.intrinsicContentSize.height,
                                   host: host)
        toggle.frame = placed.toggle
        back.frame = placed.back
        forward.frame = placed.forward
        reload.frame = placed.reload
        ask.frame = placed.ask
        askIcon.frame = ask.bounds
        // The dot sits on the bubble's top right corner, and its ring keeps it apart from the outline.
        askDot.frame = NSRect(x: ask.frame.minX + askIcon.frame.midX + 2, y: ask.frame.midY - 11, width: 9, height: 9)
        extensionBar.isHidden = placed.extensions == nil
        if let frame = placed.extensions { extensionBar.frame = frame }
        if pill.frame != placed.pill {
            pill.frame = placed.pill
            updateTrackingAreas()
        }
        insecure.compact = placed.insecureCompact
        if let frame = placed.insecure { insecure.frame = frame }
        if let frame = placed.zoom { zoomBadge.frame = frame }
        store.imagePosition = placed.storeCompact ? .imageOnly : .imageLeading
        if let frame = placed.store { store.frame = frame }
        field.frame = placed.field
        titleShown = placed.title == nil ? nil : after
        title.isHidden = placed.title == nil
        if let frame = placed.title, let after {
            title.frame = frame
            if title.stringValue != "/ " + after { title.attributedStringValue = titleText(after) }
        }
        loadGlow.fit()
    }

    private static func button(_ symbol: String, _ label: String, _ action: Selector) -> FirstClickButton {
        .icon(symbol, label, tip: MenuCommands.tip(label, action), action: action, measured: false)
    }
}

// A label over a control is only text, so a click on it goes to the control under it.
final class PassLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class AddressField: NSTextField {
    var onFocus: (() -> Void)?
    var onEditing: ((Bool) -> Void)?

    // AppKit refuses focus to a field that isn't editable, and Claude's page keeps the address read only, so a click there could never select it for a copy.
    override var acceptsFirstResponder: Bool { isSelectable }

    // AppKit won't truncate a scrolling cell, so the field truncates at rest and scrolls to follow the caret only while edited.
    func rest() {
        lineBreakMode = .byTruncatingTail
    }

    override func becomeFirstResponder() -> Bool {
        cell?.isScrollable = true
        guard super.becomeFirstResponder() else {
            rest()
            return false
        }
        onFocus?()
        onEditing?(true)
        return true
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        rest()
        onEditing?(false)
    }
}

// The engine reports a load in two or three jumps, so the glow's head keeps moving between them or it reads as a block in steps.
@MainActor
final class LoadGlow: NSView {
    // The engine reports 1 while a slow subresource still loads, so the head stops short of full until the load ends.
    static let hold = 0.9
    static let lead: CGFloat = 40
    private static let catchUp = 0.35
    private static let creep = 6.0
    private static let span = 24.0

    private let strip = GlowStrip()
    private var page: ObjectIdentifier?
    private var loading = false
    private var rest = 0.0
    private(set) var progress: Double = 0
    var tint: NSColor = .labelColor { didSet { if tint != oldValue { strip.tint = tint } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        isHidden = true
        addSubview(strip)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // The share of the pill the head shows at now, which runs ahead of the strip's frame while it flows.
    var edge: Double {
        guard bounds.width > 0, !isHidden else { return 0 }
        let offset = strip.layer?.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat ?? 0
        return rest + Double(offset / bounds.width)
    }

    var lit: NSRect { NSRect(x: 0, y: 0, width: bounds.width * rest, height: bounds.height) }

    // A capture draws each view at its frame and skips layer animations, so it stands the strip where the flow shows it.
    func pose(flowing: Bool) {
        fit()
        guard flowing, !isHidden else { return }
        strip.frame.origin.x = bounds.width * CGFloat(edge - 1)
    }

    func fit() {
        frame = superview?.bounds ?? .zero
        strip.frame = NSRect(x: bounds.width * (rest - 1), y: 0, width: bounds.width + Self.lead, height: bounds.height)
    }

    // The user switches tabs many times a day, so another page's state shows at once and only the shown page's load moves.
    func show(loading now: Bool, progress value: Double, page id: ObjectIdentifier?) {
        defer { loading = now }
        let value = min(max(value, 0.1), Self.hold)
        if id != page {
            page = id
            layer?.removeAllAnimations()
            alphaValue = 1
            isHidden = !now
            strip.layer?.removeAnimation(forKey: "hush.flow")
            if now {
                progress = value
                flow(from: value)
            }
            return
        }
        if now {
            // The engine's progress only drops when a new navigation starts, so a drop starts the glow over.
            let fresh = !loading || isHidden || value < progress
            guard fresh || value != progress else { return }
            // A new glow starts with its soft front still off the pill, so it slides in and never pops.
            let from = fresh ? -Double(Self.lead / max(bounds.width, 1)) : edge
            if fresh {
                layer?.removeAllAnimations()
                alphaValue = 1
                isHidden = false
            }
            progress = value
            flow(from: from)
        } else if loading {
            finish()
        }
    }

    // One animation that ends by itself carries the head, so a stalled load comes to rest and nothing runs at idle.
    private func flow(from start: Double) {
        let reduced = Motion.reduced
        rest = reduced ? progress : Self.hold
        fit()
        strip.layer?.removeAnimation(forKey: "hush.flow")
        guard !reduced, start < rest, bounds.width > 0 else { return }
        // The creep can pass the reported progress, so the head never goes back for a report behind it.
        let base = max(start, progress)
        let steps = 60
        var times: [NSNumber] = [], values: [CGFloat] = []
        for step in 0...steps {
            // The catch-up is over in the first second, so the samples crowd toward the start.
            let share = pow(Double(step) / Double(steps), 3)
            let time = share * Self.span
            let caught = (base - start) * (1 - exp(-time / Self.catchUp))
            let crept = (rest - base) * (1 - exp(-time / Self.creep)) / (1 - exp(-Self.span / Self.creep))
            let at = step == steps ? rest : min(start + caught + crept, rest)
            times.append(NSNumber(value: share))
            values.append(CGFloat(at - rest) * bounds.width)
        }
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.values = values
        animation.keyTimes = times
        animation.duration = Self.span
        strip.layer?.add(animation, forKey: "hush.flow")
    }

    private func finish() {
        let from = edge
        progress = 1
        rest = 1
        fit()
        strip.layer?.removeAnimation(forKey: "hush.flow")
        if !Motion.reduced, from < 1 {
            let run = CABasicAnimation(keyPath: "transform.translation.x")
            run.fromValue = CGFloat(from - 1) * bounds.width
            run.toValue = 0
            run.duration = 0.3
            run.timingFunction = Motion.enterCurve
            strip.layer?.add(run, forKey: "hush.flow")
        }
        // A new load can start before the fade ends, so the fade hides the glow only if none did.
        Motion.exit(self, name: "loadGlow", duration: 0.3) { [weak self] in
            guard let self, !self.loading else { return }
            self.isHidden = true
            self.alphaValue = 1
        }
    }
}

// The strip keeps one shape and only slides, so the glow's head looks the same at every share of a load.
@MainActor
final class GlowStrip: NSView {
    var tint: NSColor = .labelColor { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layerContentsPlacement = .scaleAxesIndependently
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsDisplay = true }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.isDark
        // Gray and Black have no hue to glow in, so those Spaces glow in the label color.
        let hued = (tint.usingColorSpace(.sRGB)?.saturationComponent ?? 0) > 0.2
        guard let color = (hued ? tint : NSColor.labelColor).usingColorSpace(.sRGB), bounds.width > LoadGlow.lead else { return }
        let peak = hued ? (dark ? 0.42 : 0.3) : (dark ? 0.16 : 0.1)
        let wash = peak * 0.35
        let head = bounds.width - LoadGlow.lead
        let ramp = min(140, head * 0.4)
        func ease(_ share: CGFloat) -> CGFloat { 0.5 * (1 + cos(.pi * min(max(share, 0), 1))) }
        // A gradient of two or three stops shows a hard line at the head, so the falloff is sampled as a curve.
        let stops = 96
        var colors: [NSColor] = [], places: [CGFloat] = []
        for stop in 0...stops {
            let x = bounds.width * CGFloat(stop) / CGFloat(stops)
            let alpha: CGFloat
            if x >= head {
                alpha = peak * ease((x - head) / LoadGlow.lead)
            } else if head - x <= ramp {
                alpha = wash + (peak - wash) * ease((head - x) / ramp)
            } else {
                alpha = wash * ease((head - ramp - x) / 320)
            }
            colors.append(color.withAlphaComponent(alpha))
            places.append(CGFloat(stop) / CGFloat(stops))
        }
        NSGradient(colors: colors, atLocations: places, colorSpace: .sRGB)?.draw(in: bounds, angle: 0)
    }
}

@MainActor
final class PillView: NSView {
    var filled = true { didSet { if filled != oldValue { needsDisplay = true } } }
    weak var field: NSTextField?

    // The field editor puts the caret where the button comes up, and the address is 16 pt tall in a 30 pt pill,
    // so until the user edits, the pill takes a click anywhere on the address and focuses it with all of it selected.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard let field, !field.isHidden, let hit, hit === self || hit.isDescendant(of: field) else { return hit }
        if field.currentEditor() == nil { return self }
        guard hit === self else { return hit }
        let inside = convert(point, from: superview)
        let frame = field.frame.insetBy(dx: 1, dy: 1)
        return field.hitTest(NSPoint(x: min(max(inside.x, frame.minX), frame.maxX), y: min(max(inside.y, frame.minY), frame.maxY))) ?? hit
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let field, field.currentEditor() == nil else { return super.mouseDown(with: event) }
        window?.makeFirstResponder(field)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    // The fill is drawn once per size, so a resized pill asks for it again.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard filled else { return }
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
}
