import AppKit
import HushCore

private final class Tint: NSView {
    var color: () -> NSColor
    init(_ color: @escaping () -> NSColor) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = color().cgColor }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// The grip on a frame's edge. It sits in the margin beside the frame, so it never covers the page.
@MainActor
final class ScreenHandle: NSView {
    static let thickness: CGFloat = 12
    let edge: ScreenEdge
    var moved: ((CGSize) -> Void)?
    var ended: ((CGSize) -> Void)?
    private var start: NSPoint?
    private let grip = Tint { NSColor.labelColor.withAlphaComponent(0.3) }

    init(edge: ScreenEdge) {
        self.edge = edge
        super.init(frame: .zero)
        grip.layer?.cornerRadius = 2
        addSubview(grip)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        let long: CGFloat = 36
        switch edge {
        case .right: grip.frame = NSRect(x: (bounds.width - 4) / 2, y: (bounds.height - long) / 2, width: 4, height: long)
        case .bottom: grip.frame = NSRect(x: (bounds.width - long) / 2, y: (bounds.height - 4) / 2, width: long, height: 4)
        case .corner: grip.frame = NSRect(x: (bounds.width - 6) / 2, y: (bounds.height - 6) / 2, width: 6, height: 6)
        }
    }

    override func resetCursorRects() {
        let position: NSCursor.FrameResizePosition = edge == .right ? .right : edge == .bottom ? .bottom : .bottomRight
        addCursorRect(bounds, cursor: .frameResize(position: position, directions: .all))
    }

    // The frame follows the pointer and moves the grip, so the pointer is read in the bar's own coordinates.
    private func point(_ event: NSEvent) -> NSPoint { superview?.convert(event.locationInWindow, from: nil) ?? .zero }
    private func moved(by event: NSEvent) -> CGSize {
        let now = point(event)
        return CGSize(width: now.x - (start?.x ?? now.x), height: now.y - (start?.y ?? now.y))
    }

    override func mouseDown(with event: NSEvent) { start = point(event) }
    override func mouseDragged(with event: NSEvent) { moved?(moved(by: event)) }
    override func mouseUp(with event: NSEvent) {
        ended?(moved(by: event))
        start = nil
    }
}

// The size bar over a page's host: a strip of controls on top and a grip on each edge of the frame. It takes clicks only on those.
@MainActor
final class ScreenBar: NSView, PageScreenChrome, NSTextFieldDelegate {
    let strip = NSView()
    let list = NSPopUpButton(frame: .zero, pullsDown: false)
    let width = LineField(string: "")
    let height = LineField(string: "")
    let times = NSTextField(labelWithString: "×")
    let rotate = FirstClickButton.icon("rotate.right", "Rotate", tip: "Rotate")
    let fit = NSPopUpButton(frame: .zero, pullsDown: true)
    let agentLabel = NSTextField(labelWithString: "Phone user agent")
    let agent = NSSwitch()
    let done = FirstClickButton(title: "Done", target: nil, action: nil)
    let right = ScreenHandle(edge: .right)
    let bottom = ScreenHandle(edge: .bottom)
    let corner = ScreenHandle(edge: .corner)
    private let outline = NSView()
    private(set) var mode: ScreenMode?
    private(set) var laidOut: ScreenLayout?
    private var frameShown = CGRect.zero
    private var room = CGRect.zero
    private var dragStart: ScreenSize?
    private var dragZoom = 1.0
    private var picks: [(item: NSMenuItem, size: ScreenSize)] = []
    private var custom: NSMenuItem?
    private var listKey: (saved: [ScreenSize], size: ScreenSize?, dropped: Set<Piece>)?

    var saved: () -> [ScreenSize] = { [] }
    var onPick: ((ScreenSizeItem) -> Void)?
    var onSize: ((ScreenSize) -> Void)?
    var onRotate: (() -> Void)?
    var onChoice: ((ScreenFitChoice) -> Void)?
    var onAgent: ((Bool) -> Void)?
    var onDone: (() -> Void)?
    var onResize: ((ScreenSize, _ ended: Bool) -> Void)?
    var onCommitted: (() -> Void)?

    private enum Piece { case agent, fit, rotate, fields }

    init() {
        super.init(frame: .zero)
        autoresizesSubviews = false
        outline.wantsLayer = true
        outline.layer?.borderWidth = 1
        outline.layer?.cornerRadius = 2
        addSubview(outline)
        strip.wantsLayer = true
        addSubview(strip)
        let wash = Tint { NSColor.labelColor.withAlphaComponent(0.04) }
        let rule = Tint { NSColor.labelColor.withAlphaComponent(0.1) }
        wash.autoresizingMask = [.width, .height]
        rule.autoresizingMask = [.width, .maxYMargin]
        strip.addSubview(wash)
        strip.addSubview(rule)
        wash.frame = strip.bounds
        for view in [list, width, height, times, rotate, fit, agentLabel, agent, done] as [NSView] { strip.addSubview(view) }
        self.rule = rule
        buildFit()
        list.controlSize = .small
        list.font = .systemFont(ofSize: 12)
        list.toolTip = "Screen size"
        fit.controlSize = .small
        fit.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        fit.toolTip = "Fit the frame to the tab, or show it at 100%"
        for field in [width, height] {
            field.controlSize = .small
            field.bezelStyle = .roundedBezel
            field.alignment = .center
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            field.delegate = self
        }
        width.toolTip = "Width in pixels"
        height.toolTip = "Height in pixels"
        times.font = .systemFont(ofSize: 12)
        times.alignment = .center
        times.textColor = .secondaryLabelColor
        agentLabel.font = .systemFont(ofSize: 12)
        agentLabel.textColor = .secondaryLabelColor
        agent.controlSize = .small
        agent.target = self
        agent.action = #selector(agentFlipped)
        agent.toolTip = "Load the page the way an iPhone asks for it"
        rotate.target = self
        rotate.action = #selector(rotated)
        done.target = self
        done.action = #selector(finished)
        done.isBordered = false
        done.bezelStyle = .regularSquare
        done.font = .systemFont(ofSize: 12, weight: .medium)
        done.contentTintColor = .labelColor
        done.restFill = true
        done.hoverFill = true
        done.toolTip = MenuCommands.tip("Done", #selector(AppController.toggleScreenSize(_:)))
        for handle in [right, bottom, corner] { addSubview(handle) }
        right.moved = { [weak self] in self?.drag(.right, $0, ended: false) }
        right.ended = { [weak self] in self?.drag(.right, $0, ended: true) }
        bottom.moved = { [weak self] in self?.drag(.bottom, $0, ended: false) }
        bottom.ended = { [weak self] in self?.drag(.bottom, $0, ended: true) }
        corner.moved = { [weak self] in self?.drag(.corner, $0, ended: false) }
        corner.ended = { [weak self] in self?.drag(.corner, $0, ended: true) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var rule: NSView?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        strip.frame = NSRect(x: 0, y: 0, width: size.width, height: ScreenFit.barHeight)
        rule?.frame = NSRect(x: 0, y: ScreenFit.barHeight - 1, width: size.width, height: 1)
        needsLayout = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self || hit === strip || hit === outline ? nil : hit
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        outline.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.18).cgColor
    }

    // MARK: PageScreenChrome

    func screenLaidOut(_ layout: ScreenLayout, mode: ScreenMode, frame: CGRect, room: CGRect) {
        laidOut = layout
        self.mode = mode
        frameShown = convert(frame, from: superview)
        self.room = convert(room, from: superview)
        showMode()
        placeEdges()
        needsLayout = true
    }

    // MARK: Controls

    private func showMode() {
        guard let mode, let layout = laidOut else { return }
        for (field, value) in [(width, mode.size.width), (height, mode.size.height)] where field.currentEditor() == nil {
            field.stringValue = String(value)
        }
        if let items = fit.menu?.items, items.count == 3 {
            items[0].title = "\(layout.percent)%"
            items[1].state = mode.choice == .fit ? .on : .off
            items[2].state = mode.choice == .actual ? .on : .off
            fit.synchronizeTitleAndSelectedItem()
        }
        agent.state = mode.phoneAgent ? .on : .off
        let key = (saved: saved(), size: Optional(mode.size), dropped: droppedPieces())
        if listKey.map({ $0.saved != key.saved || $0.size != key.size || $0.dropped != key.dropped }) ?? true { reloadList() }
    }

    func reloadList() {
        let current = mode?.size
        listKey = (saved: saved(), size: current, dropped: droppedPieces())
        picks = []
        let menu = NSMenu()
        menu.autoenablesItems = false
        let custom = NSMenuItem(title: "Custom", action: nil, keyEquivalent: "")
        custom.isHidden = true
        menu.addItem(custom)
        self.custom = custom
        let items = ScreenSizes.items(saved: saved(), current: current)
        var group = 0
        for item in items {
            let kind = Self.group(of: item)
            if kind != group, group != 0 { menu.addItem(.separator()) }
            group = kind
            let entry = ClosureItem(Self.title(of: item)) { [weak self] in
                self?.onPick?(item)
                self?.syncSelection()
            }
            if case .device(let device) = item {
                entry.subtitle = Self.text(device.size)
                picks.append((entry, device.size))
            } else if case .saved(let size) = item {
                picks.append((entry, size))
            } else if item == .save, let current, ScreenSizes.device(for: current) != nil {
                entry.isEnabled = false
            }
            menu.addItem(entry)
        }
        let dropped = droppedPieces()
        if !dropped.isEmpty {
            menu.addItem(.separator())
            if dropped.contains(.rotate) { menu.addItem(ClosureItem("Rotate") { [weak self] in self?.onRotate?() }) }
            if dropped.contains(.fit) {
                let fitted = ClosureItem("Fit") { [weak self] in self?.onChoice?(.fit) }
                fitted.state = mode?.choice == .fit ? .on : .off
                let actual = ClosureItem("100%") { [weak self] in self?.onChoice?(.actual) }
                actual.state = mode?.choice == .actual ? .on : .off
                menu.addItem(fitted)
                menu.addItem(actual)
            }
            if dropped.contains(.agent) {
                let phone = ClosureItem("Phone User Agent") { [weak self] in self?.onAgent?(self?.mode?.phoneAgent != true) }
                phone.state = mode?.phoneAgent == true ? .on : .off
                menu.addItem(phone)
            }
        }
        list.menu = menu
        syncSelection()
    }

    private func syncSelection() {
        let match = picks.first { $0.size == mode?.size }?.item
        list.select(match ?? custom)
        list.synchronizeTitleAndSelectedItem()
    }

    private static func group(of item: ScreenSizeItem) -> Int {
        switch item {
        case .device: 1
        case .saved: 2
        default: 3
        }
    }

    private static func title(of item: ScreenSizeItem) -> String {
        switch item {
        case .device(let device): device.name
        case .saved(let size): text(size)
        case .save: "Save This Size"
        case .remove: "Remove This Size"
        case .fill: "Fill the Tab"
        }
    }

    static func text(_ size: ScreenSize) -> String { "\(size.width) × \(size.height)" }

    var listTitles: [String] { list.menu?.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map(\.title) ?? [] }

    private func buildFit() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(NSMenuItem(title: "100%", action: nil, keyEquivalent: ""))
        menu.addItem(ClosureItem("Fit") { [weak self] in self?.onChoice?(.fit) })
        menu.addItem(ClosureItem("100%") { [weak self] in self?.onChoice?(.actual) })
        fit.menu = menu
    }

    @objc private func rotated() { onRotate?() }
    @objc private func agentFlipped() { onAgent?(agent.state == .on) }
    @objc private func finished() { onDone?() }

    // MARK: Fields

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let field = control as? NSTextField else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commit(field)
            onCommitted?()
        case #selector(NSResponder.cancelOperation(_:)):
            if let mode { field.stringValue = String(field === width ? mode.size.width : mode.size.height) }
            onCommitted?()
        default:
            return false
        }
        return true
    }

    func controlTextDidEndEditing(_ note: Notification) {
        if let field = note.object as? NSTextField { commit(field) }
    }

    private func commit(_ field: NSTextField) {
        guard let mode else { return }
        let wide = field === width
        guard let value = ScreenFit.typed(field.stringValue, height: !wide) else {
            field.stringValue = String(wide ? mode.size.width : mode.size.height)
            return
        }
        field.stringValue = String(value)
        var size = mode.size
        if wide { size.width = value } else { size.height = value }
        if size != mode.size { onSize?(size) }
    }

    // MARK: Drag

    private func drag(_ edge: ScreenEdge, _ move: CGSize, ended: Bool) {
        if dragStart == nil, let mode, let laidOut {
            dragStart = mode.size
            dragZoom = laidOut.zoom
        }
        guard let start = dragStart else { return }
        onResize?(ScreenFit.dragged(start, edge: edge, by: move, zoom: dragZoom), ended)
        if ended { dragStart = nil }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        placeControls()
        if listKey?.dropped != droppedPieces() { reloadList() }
    }

    private let gap: CGFloat = 8
    private let listWidth: CGFloat = 124
    private let fieldWidth: CGFloat = 54
    private let fitWidth: CGFloat = 74

    private var agentWidth: CGFloat { ceil(agentLabel.intrinsicContentSize.width) + 6 + 38 }

    private func needed(_ pieces: Set<Piece>) -> CGFloat {
        var total = listWidth + gap + 56
        if pieces.contains(.fields) { total += gap + fieldWidth + 14 + fieldWidth }
        if pieces.contains(.rotate) { total += gap + 24 }
        if pieces.contains(.fit) { total += gap + fitWidth }
        if pieces.contains(.agent) { total += gap * 2 + agentWidth }
        return total
    }

    // A pane too narrow for the whole bar gives up the controls on the right first, and the size list holds them.
    private func droppedPieces() -> Set<Piece> {
        var shown: Set<Piece> = [.agent, .fit, .rotate, .fields]
        for piece in [Piece.agent, .fit, .rotate, .fields] where needed(shown) > bounds.width - 16 { shown.remove(piece) }
        return Set([Piece.agent, .fit, .rotate, .fields]).subtracting(shown)
    }

    private func placeControls() {
        let dropped = droppedPieces()
        let shown = Set([Piece.agent, .fit, .rotate, .fields]).subtracting(dropped)
        width.isHidden = dropped.contains(.fields)
        height.isHidden = width.isHidden
        times.isHidden = width.isHidden
        rotate.isHidden = dropped.contains(.rotate)
        fit.isHidden = dropped.contains(.fit)
        agent.isHidden = dropped.contains(.agent)
        agentLabel.isHidden = agent.isHidden
        var x = max((bounds.width - needed(shown)) / 2, 8)
        let mid = ScreenFit.barHeight / 2
        func put(_ view: NSView, _ w: CGFloat, _ h: CGFloat) {
            view.frame = NSRect(x: x.rounded(), y: (mid - h / 2).rounded(), width: w, height: h)
            x += w
        }
        put(list, listWidth, 22)
        x += gap
        if shown.contains(.fields) {
            put(width, fieldWidth, 22)
            put(times, 14, 16)
            put(height, fieldWidth, 22)
            x += gap
        }
        if shown.contains(.rotate) {
            put(rotate, 24, 22)
            x += gap
        }
        if shown.contains(.fit) {
            put(fit, fitWidth, 22)
            x += gap
        }
        if shown.contains(.agent) {
            x += gap
            agentLabel.sizeToFit()
            put(agentLabel, ceil(agentLabel.frame.width), 16)
            x += 6
            put(agent, 38, 20)
            x += gap
        }
        put(done, 56, 22)
    }

    // The grips sit just outside the frame, in the margin, and only at an edge the room still shows.
    private func placeEdges() {
        let t = ScreenHandle.thickness
        let frame = frameShown
        let cut = frame.intersection(room)
        let rightShown = frame.maxX <= room.maxX + 0.5
        let bottomShown = frame.maxY <= room.maxY + 0.5
        right.isHidden = !rightShown
        bottom.isHidden = !bottomShown
        corner.isHidden = !(rightShown && bottomShown)
        right.frame = NSRect(x: frame.maxX, y: cut.minY, width: t, height: cut.height)
        bottom.frame = NSRect(x: cut.minX, y: frame.maxY, width: cut.width, height: t)
        corner.frame = NSRect(x: frame.maxX, y: frame.maxY, width: t, height: t)
        outline.frame = cut.insetBy(dx: -1, dy: -1)
        for handle in [right, bottom, corner] { handle.needsLayout = true }
        window?.invalidateCursorRects(for: right)
    }
}
