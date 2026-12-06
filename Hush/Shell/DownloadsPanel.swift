import AppKit
import HushCore
import UniformTypeIdentifiers

// The Space bar's button for this session's downloads, with a ring that fills while one runs.
@MainActor
final class DownloadsButton: HoverView {
    var onClick: (() -> Void)?
    // The button turns bright once the session has a download, so an empty list stays out of the way.
    var has = false { didSet { if has != oldValue { needsDisplay = true } } }
    var open = false { didSet { if open != oldValue { needsDisplay = true } } }
    var ring: Double? { didSet { if ring != oldValue { needsDisplay = true } } }
    var lit: Bool { hovered || open }
    var strength: CGFloat { has || open ? 0.9 : hovered ? 0.6 : 0.35 }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Downloads")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        if lit {
            NSColor.labelColor.withAlphaComponent(open ? 0.12 : 0.08).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        guard let ring else { return mark("arrow.down.circle.fill", size: 15, weight: .medium) }
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let radius: CGFloat = 8
        let track = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        track.lineWidth = 1.5
        NSColor.labelColor.withAlphaComponent(0.2).setStroke()
        track.stroke()
        // The view is flipped, so a growing angle runs clockwise from the top.
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: radius, startAngle: -90, endAngle: -90 + 360 * ring)
        arc.lineWidth = 1.5
        arc.lineCapStyle = .round
        NSColor.controlAccentColor.setStroke()
        arc.stroke()
        mark("arrow.down", size: 8.5, weight: .bold)
    }

    // A palette color would paint over the arrow cut out of the filled circle, so the symbol is tinted as one shape.
    // The drawing handler reads the label color at each draw, so one image per symbol follows the appearance.
    private static var tints: [String: NSImage] = [:]

    private func mark(_ name: String, size: CGFloat, weight: NSFont.Weight) {
        let key = "\(name) \(size) \(weight.rawValue)"
        if Self.tints[key] == nil {
            let style = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(style) else { return }
            Self.tints[key] = NSImage(size: symbol.size, flipped: false) { rect in
                symbol.draw(in: rect)
                NSColor.labelColor.set()
                rect.fill(using: .sourceAtop)
                return true
            }
        }
        guard let tinted = Self.tints[key] else { return }
        let frame = NSRect(x: bounds.midX - tinted.size.width / 2, y: bounds.midY - tinted.size.height / 2,
                           width: tinted.size.width, height: tinted.size.height)
        tinted.draw(in: frame, from: .zero, operation: .sourceOver, fraction: strength, respectFlipped: true, hints: nil)
    }
}

// This session's downloads, in a panel over the sidebar's lower part that the Downloads button opens.
@MainActor
final class DownloadsPanel: RaisedCard {
    static let shownRows = 6
    private static let inset: CGFloat = 4
    private static let step = ListLayout.rowHeight + ListLayout.rowGap

    var onAction: ((String, DownloadAction) -> Void)?
    let scroll = NSScrollView()
    let list = DownloadRows()
    let empty = NSTextField(labelWithString: "No downloads yet")
    private let fades = ScrollFades()
    var topFade: EdgeFade { fades.top }
    var bottomFade: EdgeFade { fades.bottom }
    private(set) var rows: [String: TabRowView] = [:]
    private(set) var downloads: [DownloadList.Entry] = []

    var height: CGFloat {
        guard !downloads.isEmpty else { return 44 }
        // Half of the next row shows under the fade, so a full panel reads as a list that scrolls.
        guard downloads.count <= Self.shownRows else { return (CGFloat(Self.shownRows) + 0.5) * Self.step + 2 * Self.inset }
        return CGFloat(downloads.count) * Self.step - ListLayout.rowGap + 2 * Self.inset
    }

    init() {
        super.init(radius: 14)
        isHidden = true
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        empty.font = .systemFont(ofSize: 12)
        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        list.opens = { [weak self] id in self?.downloads.first { $0.id == id }?.state == .done }
        list.onOpen = { [weak self] id in self?.onAction?(id, .open) }
        list.onDrag = { [weak self] id, event, row in self?.onAction?(id, .drag(event, from: row)) }
        addSubview(scroll)
        addSubview(empty)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipMoved), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
    }

    // A scroll moves the rows under a still pointer, so the hover is read again with the fades.
    @objc private func clipMoved() {
        placeFades()
        list.pointer(list.pointerInWindow)
    }

    // A row cut off at an edge would look broken, so it fades out there the way the tab list's rows do.
    private func placeFades() {
        fades.place(in: scroll, documentHeight: list.frame.height, inset: Self.inset)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    // A click on the panel's edge would go on to the sidebar and take focus off the page, so it stops here.
    override func mouseDown(with event: NSEvent) {}

    func show(_ next: [DownloadList.Entry], animated: Bool) {
        let ids = Set(next.map(\.id))
        for (id, row) in rows where !ids.contains(id) {
            row.removeFromSuperview()
            rows[id] = nil
        }
        var fresh: [TabRowView] = []
        for download in next {
            let id = download.id
            let row = rows[id] ?? {
                let made = TabRowView(id: id, closable: true)
                made.onClose = { [weak self] in self?.close(id) }
                made.menuProvider = { [weak self] in self?.menu(for: id) }
                made.onPress = { [weak self] in
                    guard let self, list.opens?(id) == true else { return false }
                    onAction?(id, .open)
                    return true
                }
                list.addSubview(made)
                rows[id] = made
                fresh.append(made)
                return made
            }()
            let type = UTType(filenameExtension: (download.name as NSString).pathExtension) ?? .data
            row.set(title: download.name, icon: NSWorkspace.shared.icon(for: type), selected: false)
            row.setDetail(download.detail, tip: download.tip)
            row.setProgress(download.progress)
            row.setClose(download.state == .running ? "Cancel Download" : "Remove from List", always: download.state == .running)
        }
        downloads = next
        empty.isHidden = !next.isEmpty
        scroll.isHidden = next.isEmpty
        needsLayout = true
        // A download adds its row while the user looks at the others, so the row fades in.
        if animated { for row in fresh { Motion.enter(row, name: "downloadRow", scale: nil, duration: 0.15) } }
    }

    override func layout() {
        super.layout()
        let inset = Self.inset
        scroll.frame = bounds.insetBy(dx: 0, dy: inset)
        list.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(0, CGFloat(downloads.count) * Self.step - ListLayout.rowGap))
        for (index, download) in downloads.enumerated() {
            rows[download.id]?.frame = NSRect(x: inset, y: CGFloat(index) * Self.step, width: list.bounds.width - 2 * inset,
                                              height: ListLayout.rowHeight)
        }
        let size = empty.cell?.cellSize ?? .zero
        empty.frame = NSRect(x: 0, y: (bounds.height - size.height) / 2, width: bounds.width, height: size.height)
        placeFades()
        list.pointer(list.pointerInWindow)
    }

    private func close(_ id: String) {
        let running = downloads.first { $0.id == id }?.state == .running
        onAction?(id, running ? .cancel : .remove)
    }

    private func menu(for id: String) -> NSMenu? {
        guard let download = downloads.first(where: { $0.id == id }) else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ action: DownloadAction) {
            menu.addItem(ClosureItem(title) { [weak self] in self?.onAction?(id, action) })
        }
        switch download.state {
        case .running:
            add("Cancel Download", .cancel)
        case .done:
            add("Open", .open)
            add("Show in Finder", .reveal)
            menu.addItem(.separator())
            add("Remove from List", .remove)
        case .failed, .cancelled:
            add("Remove from List", .remove)
        }
        return menu
    }
}

// Per-row areas lose their exit when a row leaves under the pointer, so one area on the list lights one row.
@MainActor
final class DownloadRows: NSView {
    var opens: ((String) -> Bool)?
    var onOpen: ((String) -> Void)?
    var onDrag: ((_ id: String, _ event: NSEvent, _ row: NSView) -> Void)?
    private(set) weak var lit: TabRowView?
    private(set) var pointerInWindow: NSPoint?
    private var press: (row: TabRowView, start: NSPoint)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { pointer(event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { pointer(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { pointer(nil) }

    private func row(at inWindow: NSPoint) -> TabRowView? {
        let point = convert(inWindow, from: nil)
        guard !isHiddenOrHasHiddenAncestor, visibleRect.contains(point) else { return nil }
        return subviews.first { $0.frame.contains(point) } as? TabRowView
    }

    func pointer(_ inWindow: NSPoint?) {
        pointerInWindow = inWindow
        let row = inWindow.flatMap(row)
        guard row !== lit else { return }
        lit?.hovering = false
        row?.hovering = true
        lit = row
    }

    // A finished download opens on release, so a press that turns into a drag never opens it.
    override func mouseDown(with event: NSEvent) {
        guard let row = row(at: event.locationInWindow), opens?(row.id) == true else { return }
        press = (row, convert(event.locationInWindow, from: nil))
        row.pressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let (row, start) = press else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard max(abs(point.x - start.x), abs(point.y - start.y)) > 4 else { return }
        // AppKit's drag session takes the mouse up, so the press ends here.
        press = nil
        row.pressed = false
        onDrag?(row.id, event, row)
    }

    override func mouseUp(with event: NSEvent) {
        guard let (row, _) = press else { return }
        press = nil
        row.pressed = false
        onOpen?(row.id)
    }
}
