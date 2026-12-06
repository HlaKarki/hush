import AppKit
import HushCore

// The window's root: the Space's tint behind everything, the sidebar on the left, and the toolbar over the page's rounded card.
@MainActor
final class ShellView: NSView {
    let sidebar: SidebarView
    let toolbar: ToolbarView
    let card = CardView()
    private(set) lazy var devBar = Later<DevBar>({ DevBar() }, placed: { [weak self] bar in
        guard let self else { return }
        bar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor, constant: ToolbarView.height),
            bar.heightAnchor.constraint(equalToConstant: DevBar.height),
            bar.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        ])
    })
    let edge = SidebarEdge()
    private var sidebarWidth: NSLayoutConstraint!
    private var sidebarLeading: NSLayoutConstraint!
    private var cardLeading: NSLayoutConstraint!
    // A floating sidebar mustn't push the page, so the card pins to the window edge while it's out.
    private var cardAtEdge: NSLayoutConstraint!
    private var cardInsets: [NSLayoutConstraint] = []
    private var cardTop: NSLayoutConstraint!
    private var cardTrailing: NSLayoutConstraint!
    private weak var panel: NSView?
    private var devBarWanted = false
    private var filled = false
    private var pointerArea: NSTrackingArea?
    var tint: NSColor = .systemBlue {
        didSet {
            needsDisplay = true
            sidebar.backdropChanged()
            toolbar.askDot.needsDisplay = true
            toolbar.loadGlow.tint = tint
            if sidebarPeeking { sidebar.layer?.backgroundColor = background.cgColor }
            onTint?(tint, blending)
        }
    }
    enum Blend { case ease(CFTimeInterval), spring(Double) }
    // A blend or a spring hands the panels its motion with the tint, so a shown panel moves with the window.
    private var blending: Blend?
    var onTint: ((NSColor, Blend?) -> Void)?
    var onPointer: ((NSPoint?) -> Void)?
    // The card moved, so anything placed from its frame lays out again.
    var onDockMoved: (() -> Void)?
    private lazy var sidebarDock = dock("sidebarDock", shown: 1, step: { $0.stepSidebar($1) }, end: { $0.restSidebar() })
    private lazy var panelDock = dock("panelDock", shown: 0, step: { $0.stepPanel($1) }, end: {
        $0.placePanel()
        $0.finishPanel()
    })
    private var panelDone: (() -> Void)?
    var onSidebarResized: ((CGFloat) -> Void)?
    private(set) var sidebarSize = SidebarView.width
    private(set) var sidebarShown = true
    private(set) var sidebarPeeking = false
    private(set) var panelShown = false
    static let panelWidth: CGFloat = 360

    init(sidebar: SidebarView, toolbar: ToolbarView) {
        self.sidebar = sidebar
        self.toolbar = toolbar
        super.init(frame: .zero)
        wantsLayer = true
        sidebar.wantsLayer = true
        for view in [sidebar, toolbar, card, devBar.slot, edge] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        sidebar.backdrop = { [weak self] in self?.background ?? .windowBackgroundColor }
        toolbar.backdrop = { [weak self] in self?.background ?? .windowBackgroundColor }
        edge.width = { [weak self] in self?.sidebarSize ?? SidebarView.width }
        edge.onDrag = { [weak self] in self?.resizeSidebar($0) }
        edge.onEnd = { [weak self] in
            guard let self else { return }
            onSidebarResized?(sidebarSize)
        }
        sidebarWidth = sidebar.widthAnchor.constraint(equalToConstant: SidebarView.width)
        sidebarLeading = sidebar.leadingAnchor.constraint(equalTo: leadingAnchor)
        cardLeading = card.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor)
        cardAtEdge = card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8)
        cardTop = card.topAnchor.constraint(equalTo: topAnchor, constant: ToolbarView.height)
        cardTrailing = trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: 8)
        cardInsets = [
            cardTop,
            bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: 8),
        ]
        NSLayoutConstraint.activate([
            sidebarLeading,
            sidebar.topAnchor.constraint(equalTo: topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: bottomAnchor),
            sidebarWidth,
            cardLeading,
            edge.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            edge.topAnchor.constraint(equalTo: topAnchor),
            edge.bottomAnchor.constraint(equalTo: bottomAnchor),
            edge.widthAnchor.constraint(equalToConstant: 5),
            toolbar.topAnchor.constraint(equalTo: topAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: ToolbarView.height),
            toolbar.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: 8),
            cardTrailing,
        ] + cardInsets)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = background.cgColor
        if sidebarPeeking { sidebar.layer?.backgroundColor = background.cgColor }
    }

    // A blend fixes the color when it runs, and the peek and a drag ask outside a drawing pass, so this pins the window's own appearance.
    var background: NSColor {
        var color = NSColor.windowBackgroundColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = NSColor.windowBackgroundColor.blended(withFraction: 0.22, of: tint) ?? .windowBackgroundColor
        }
        return color
    }

    // A pointer's Space switch slides the list in, so the color blends over the same time and the two read as one move.
    func blendTint(to color: NSColor, duration: CFTimeInterval = 0.2) {
        retint(to: color, blend: .ease(duration)) { layer, from, to, name in
            Motion.recolor(layer, from: from, to: to, name: name, duration: duration)
        }
        sidebar.backdropChanged(blend: duration)
        toolbar.askDot.needsDisplay = true
    }

    private func retint(to color: NSColor, blend: Blend, _ animate: (CALayer, CGColor, CGColor, String?) -> Void) {
        let shown = layer.map { $0.presentation()?.backgroundColor ?? $0.backgroundColor }
        let peekShown = sidebarPeeking ? sidebar.layer.map { $0.presentation()?.backgroundColor ?? $0.backgroundColor } : nil
        blending = blend
        tint = color
        blending = nil
        let to = background.cgColor
        if let layer, let from = shown ?? nil { animate(layer, from, to, "tint") }
        if let peek = sidebar.layer, let from = peekShown ?? nil { animate(peek, from, to, nil) }
    }

    // The fingers pick the blend, so the color follows them with no animation of its own.
    func tint(between from: NSColor, and to: NSColor, progress: CGFloat) {
        layer?.removeAnimation(forKey: "hush.recolor")
        sidebar.layer?.removeAnimation(forKey: "hush.recolor")
        tint = from.blended(withFraction: min(max(progress, 0), 1), of: to) ?? to
    }

    // A swipe's settle springs the list, so the color rides the same spring from where the fingers left it.
    func springTint(to color: NSColor, velocity: Double) {
        retint(to: color, blend: .spring(velocity)) { layer, from, to, name in
            Motion.respring(layer, from: from, to: to, velocity: velocity, name: name)
        }
        toolbar.askDot.needsDisplay = true
    }

    func resizeSidebar(_ width: CGFloat) {
        sidebarSize = min(max(width, SidebarView.widths.lowerBound), SidebarView.widths.upperBound)
        if sidebarShown { sidebarWidth.constant = sidebarSize }
    }

    // The toolbar stays over the page when the sidebar hides, so the traffic lights stay too and its buttons start past them.
    func showSidebar(_ shown: Bool, animated: Bool = false) {
        if !shown { sidebar.showDownloads(false) }
        let changes = animated && shown != sidebarShown && !sidebarPeeking && !filled && window != nil
        let moves = changes && !Motion.reduced
        sidebarShown = shown
        toolbar.sidebarShown = shown
        guard moves else {
            sidebarDock.set(shown ? 1 : 0)
            restSidebar()
            if changes, shown { Motion.enter(sidebar, name: "sidebarDock", scale: nil, duration: 0.1) }
            return
        }
        if !sidebarDock.running {
            settle()
            sidebar.isHidden = false
            sidebarWidth.constant = sidebarSize
            sidebarDock.set(shown ? 0 : 1)
            stepSidebar(sidebarDock.shown)
        }
        // The handle would resize a sidebar that is still on its way.
        edge.isHidden = true
        sidebarDock.move(to: shown ? 1 : 0, full: shown ? DockMotion.showTime : DockMotion.hideTime)
    }

    private func restSidebar() {
        let shown = sidebarShown
        settle()
        sidebar.isHidden = !shown
        edge.isHidden = !shown
        sidebarWidth.constant = shown ? sidebarSize : 0
        cardLeading.constant = shown || filled ? 0 : 8
        toolbar.lights = shown ? 0 : 1
        updateTrackingAreas()
        onDockMoved?()
    }

    // The sidebar keeps its width and leaves by its leading edge, so its rows never lay out again while the card follows it.
    private func stepSidebar(_ shown: Double) {
        let place = DockMotion.sidebar(shown: shown, width: sidebarSize)
        sidebarLeading.constant = Self.onPixel(place.leading)
        cardLeading.constant = Self.onPixel(place.gap)
        toolbar.lights = place.lights
        onDockMoved?()
    }

    private func stepPanel(_ shown: Double) {
        cardTrailing.constant = Self.onPixel(DockMotion.panel(shown: shown, width: Self.panelWidth))
        onDockMoved?()
    }

    private static func onPixel(_ value: Double) -> CGFloat { (value * 2).rounded() / 2 }

    private func dock(_ name: String, shown: Double, step: @escaping (ShellView, Double) -> Void, end: @escaping (ShellView) -> Void) -> Motion.Dock {
        let made = Motion.Dock(name: name, host: self, shown: shown)
        made.onStep = { [weak self] shown in self.map { step($0, shown) } }
        made.onEnd = { [weak self] in self.map(end) }
        return made
    }

    // The share of its room each one shows while it moves, for debug.state.
    var sidebarDocking: Double? { sidebarDock.running ? sidebarDock.shown : nil }
    var panelDocking: Double? { panelDock.running ? panelDock.shown : nil }

    var dockSteps: [Int] { [sidebarDock.steps, panelDock.steps] }

    func stepDocks() {
        sidebarDock.step()
        panelDock.step()
    }

    // A test reads frames right after a key, so a test instance ends a move unless its clock is held.
    func landDocks(unlessFrozen: Bool = false) {
        sidebarDock.land(unlessFrozen: unlessFrozen)
        panelDock.land(unlessFrozen: unlessFrozen)
    }

    // Arc's hidden sidebar slides out over the page and back, and the page stays where it is.
    func peekSidebar(_ on: Bool) {
        guard !sidebarShown, on != sidebarPeeking else { return }
        sidebarDock.land()
        if !on { sidebar.showDownloads(false) }
        sidebarPeeking = on
        if on {
            cardLeading.isActive = false
            cardAtEdge.isActive = true
            sidebarWidth.constant = sidebarSize
            sidebarLeading.constant = 0
            float(true)
            sidebar.isHidden = false
            layoutSubtreeIfNeeded()
        }
        // The shadow reaches past the sidebar's edge, so it travels a little further to leave none behind.
        let distance = sidebarSize + (sidebar.layer?.shadowRadius ?? 0) + 4
        Motion.slide(sidebar, name: "sidebar", out: !on, distance: distance, duration: on ? 0.2 : 0.15) { [weak self] in
            guard let self, !on, !sidebarPeeking, !sidebarShown, !sidebarDock.running else { return }
            settle()
            sidebar.isHidden = true
        }
    }

    private func settle() {
        Motion.halt(sidebar)
        sidebarPeeking = false
        sidebarLeading.constant = 0
        sidebarWidth.constant = 0
        cardAtEdge.isActive = false
        cardLeading.isActive = true
        float(false)
    }

    // The toolbar and the card come after the sidebar in the subview order, so a floating sidebar moves above them to take clicks.
    private func float(_ on: Bool) {
        guard let layer = sidebar.layer else { return }
        layer.backgroundColor = on ? background.cgColor : nil
        layer.cornerRadius = on ? 10 : 0
        layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        layer.shadowOpacity = on ? 0.3 : 0
        layer.shadowRadius = 14
        layer.shadowOffset = .zero
        shapeShadow()
        var order = subviews.filter { $0 !== sidebar }
        order.insert(sidebar, at: on ? (order.firstIndex(of: devBar.made ?? devBar.slot) ?? -1) + 1 : 0)
        if order != subviews { subviews = order }
    }

    // Without a path the shadow is drawn from the sidebar's contents on every frame of a slide.
    private func shapeShadow() {
        guard let layer = sidebar.layer else { return }
        guard sidebarPeeking else { return layer.shadowPath = nil }
        let box = layer.bounds, radius = layer.cornerRadius
        let path = CGMutablePath()
        path.move(to: CGPoint(x: box.minX, y: box.minY))
        path.addArc(tangent1End: CGPoint(x: box.maxX, y: box.minY), tangent2End: CGPoint(x: box.maxX, y: box.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: box.maxX, y: box.maxY), tangent2End: CGPoint(x: box.minX, y: box.maxY), radius: radius)
        path.addLine(to: CGPoint(x: box.minX, y: box.maxY))
        path.closeSubpath()
        layer.shadowPath = path
    }

    override func layout() {
        super.layout()
        if sidebarPeeking { shapeShadow() }
    }

    private func showWindowButtons(_ shown: Bool) {
        for kind in NSWindow.ButtonType.traffic {
            window?.standardWindowButton(kind)?.isHidden = !shown
        }
    }

    // Only a hidden sidebar watches the pointer, so a docked one costs nothing.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        pointerArea = nil
        guard !sidebarShown else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseMoved(with event: NSEvent) { onPointer?(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { onPointer?(nil) }

    // A full screen page gets the whole window, edge to edge. Undoing it leaves the sidebar to the caller.
    func fill(_ on: Bool) {
        landDocks()
        if on { showSidebar(false) }
        cardLeading.constant = on ? 0 : 8
        for inset in cardInsets { inset.constant = on ? 0 : 8 }
        card.layer?.cornerRadius = on ? 0 : 10
        card.layer?.borderWidth = on ? 0 : 0.5
        filled = on
        toolbar.isHidden = on
        showWindowButtons(!on)
        placeDevBar()
        placePanel()
    }

    // The panel sits beside the page, not over it, so it runs as tall as the card in a column at the right.
    func dock(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        if view.superview !== self { addSubview(view) }
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: card.topAnchor),
            view.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: card.trailingAnchor, constant: 8),
            view.widthAnchor.constraint(equalToConstant: Self.panelWidth),
        ])
        panel = view
        placePanel()
    }

    // `done` runs once the panel has left, or at once when nothing moves, and always before the next call changes the panel.
    @discardableResult
    func showPanel(_ on: Bool, animated: Bool = false, done: @escaping () -> Void = {}) -> Bool {
        let moves = animated && on != panelShown && !filled && !Motion.reduced && window != nil && panel != nil
        finishPanel()
        panelShown = on
        guard moves else {
            panelDock.set(on ? 1 : 0)
            placePanel()
            done()
            return false
        }
        panelDone = done
        if !panelDock.running { panelDock.set(on ? 0 : 1) }
        panel?.isHidden = false
        stepPanel(panelDock.shown)
        panelDock.move(to: on ? 1 : 0, full: on ? DockMotion.showTime : DockMotion.hideTime)
        return true
    }

    private func finishPanel() {
        let done = panelDone
        panelDone = nil
        done?()
    }

    // A full screen page takes the whole window, so the panel hides until it ends and then comes back.
    private func placePanel() {
        panelDock.land()
        let shown = panelShown && !filled
        panel?.isHidden = !shown
        cardTrailing.constant = filled ? 0 : shown ? 8 + Self.panelWidth + 8 : 8
    }

    // The bar goes between the toolbar and the card, so the card moves down under it.
    func showDevBar(_ url: URL?, site: String?) {
        devBarWanted = url != nil
        if let url { devBar.view.show(url, site: site ?? "") }
        placeDevBar()
    }

    private func placeDevBar() {
        let shown = devBarWanted && !filled
        devBar.made?.isHidden = !shown
        cardTop.constant = filled ? 0 : shown ? ToolbarView.height + DevBar.height + 6 : ToolbarView.height
    }
}

// The drag measures from the press, so a width clamped mid-drag comes back under the pointer.
@MainActor
final class SidebarEdge: NSView {
    var width: (() -> CGFloat)?
    var onDrag: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    private var press: (x: CGFloat, width: CGFloat)?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func mouseDown(with event: NSEvent) {
        press = (event.locationInWindow.x, width?() ?? SidebarView.width)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        onDrag?(press.width + event.locationInWindow.x - press.x)
    }

    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        press = nil
        onEnd?()
    }
}

@MainActor
final class CardView: NSView {
    // A split's panes carry their own cards, so this one steps back to let the Space's color show between them.
    var bare = false {
        didSet { if bare != oldValue { needsDisplay = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = bare ? nil : NSColor.textBackgroundColor.cgColor
        layer?.borderColor = bare ? nil : NSColor.labelColor.withAlphaComponent(0.1).cgColor
    }
}

enum SpaceColor {
    static let palette: [(name: String, hex: String)] = [
        ("Blue", "#6B7DD9"), ("Purple", "#8F6BF0"), ("Pink", "#E0609E"), ("Red", "#D9383D"), ("Orange", "#E8853A"),
        ("Yellow", "#D6A82B"), ("Green", "#40B380"), ("Teal", "#34A8B5"), ("Gray", "#8A8F98"), ("Black", "#000000"),
    ]
    private static let defaults = ["general": "Blue", "campus": "Red", "office": "Purple", "personal": "Green"]
    private static let fallback = ["Teal", "Orange", "Pink", "Yellow", "Gray"]

    // spaces.json can set "#RRGGBB" per Space. Anything else falls back to a fixed color for that Space.
    static func color(for space: Space, at index: Int) -> NSColor {
        parse(hex(for: space, at: index)) ?? .systemBlue
    }

    // A custom hex in spaces.json has no name, so the Color menu shows no check for it.
    static func name(for space: Space, at index: Int) -> String? {
        name(hex: hex(for: space, at: index))
    }

    static func name(hex: String) -> String? {
        palette.first { $0.hex.caseInsensitiveCompare(hex) == .orderedSame }?.name
    }

    private static let pale = NSColor(srgbRed: 0.92, green: 0.92, blue: 0.93, alpha: 1)

    // Black has no contrast with a dark sidebar, so a dot, disc or ring in a color that dark draws pale there.
    static func mark(_ color: NSColor, in appearance: NSAppearance) -> NSColor {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return SpaceInk.palesMarks(red: Double(rgb.redComponent), green: Double(rgb.greenComponent), blue: Double(rgb.blueComponent),
                                   darkSidebar: dark) ? pale : color
    }

    static func unused(in spaces: [Space]) -> String {
        let shown = Set(spaces.enumerated().map { hex(for: $1, at: $0).uppercased() })
        return palette.first { !shown.contains($0.hex) }?.hex ?? palette[0].hex
    }

    static func hex(_ color: NSColor) -> String {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        func byte(_ part: CGFloat) -> Int { Int((part * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
    }

    static func hex(for space: Space, at index: Int) -> String {
        if let hex = space.color, parse(hex) != nil { return hex }
        let name = defaults[space.id] ?? fallback[index % fallback.count]
        return palette.first { $0.name == name }?.hex ?? palette[0].hex
    }

    static func parse(_ hex: String) -> NSColor? {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
                       blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}

// AppKit pins the traffic lights 16 pt under the window's top and puts them back there on every titlebar layout, so each time it does they go
// back on the toolbar's row.
@MainActor
final class WindowLights {
    private weak var window: NSWindow?
    private let row: CGFloat
    private var watching: [NSObjectProtocol] = []
    private var again = false

    init(window: NSWindow, row: CGFloat) {
        self.window = window
        self.row = row
        let watch = { [weak self] (name: Notification.Name, sender: AnyObject) in
            NotificationCenter.default.addObserver(forName: name, object: sender, queue: nil) { _ in MainActor.assumeIsolated { self?.moved() } }
        }
        for light in NSWindow.ButtonType.traffic.compactMap(window.standardWindowButton) {
            light.postsFrameChangedNotifications = true
            watching.append(watch(NSView.frameDidChangeNotification, light))
        }
        watching += [NSWindow.didResizeNotification, NSWindow.didUpdateNotification].map { watch($0, window) }
        place()
    }

    deinit { watching.forEach(NotificationCenter.default.removeObserver) }

    // The zoom light ignores a move made while AppKit announces its own move, so one more pass runs once that announcement is over.
    private func moved() {
        place()
        guard !again else { return }
        again = true
        DispatchQueue.main.async { [weak self] in
            self?.again = false
            self?.place()
        }
    }

    private func place() {
        // Full screen moves the lights into its own titlebar window, so they are left where AppKit puts them there.
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        for light in NSWindow.ButtonType.traffic.compactMap(window.standardWindowButton) {
            guard light.window === window, let bar = light.superview else { continue }
            let middle = bar.convert(NSPoint(x: 0, y: window.frame.height - row), from: nil).y
            let y = (middle - light.frame.height / 2).rounded()
            if abs(light.frame.minY - y) > 0.01 { light.setFrameOrigin(NSPoint(x: light.frame.minX, y: y)) }
        }
    }
}
