import AppKit
import HushCore

// The title's history: a floating card under the header, its chats grouped by the day the user last asked, with one mark a row.
@MainActor
final class HistoryMenu: NSView, NSTextFieldDelegate {
    static let width: CGFloat = 300
    static let side: CGFloat = 12
    static let searchHeight: CGFloat = 34
    static let footerHeight: CGFloat = 34
    static let groupHeight: CGFloat = 24
    static let rowHeight: CGFloat = 30

    let search = LineField(string: "")
    let scroll = NSScrollView()
    let list = HistoryList()
    let clear = FirstClickButton(title: "Clear finished chats", target: nil, action: nil)
    private let magnifier = NSImageView()
    private let searchRule = NSView()
    private let footerRule = NSView()
    private let empty = NSTextField(labelWithString: "No chats match")
    private var items: [ChatHistory.Item] = []
    private(set) var groups: [ChatHistory.Group] = []
    private var menuFor: ((String) -> NSMenu?)?
    private var clearable = false
    private var selected: String?
    private var opened = false
    var onOpen: ((String) -> Void)?
    var onClear: (() -> Void)?
    var onClose: (() -> Void)?
    var onResize: (() -> Void)?
    var emptyShown: Bool { !empty.isHidden }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        wantsLayer = true
        search.isBordered = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.font = .systemFont(ofSize: 13)
        search.placeholderString = "Search chats"
        search.delegate = self
        magnifier.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        magnifier.contentTintColor = .secondaryLabelColor
        searchRule.wantsLayer = true
        footerRule.wantsLayer = true
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipMoved), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
        list.onOpen = { [weak self] name in self?.onOpen?(name) }
        clear.isBordered = false
        clear.bezelStyle = .regularSquare
        clear.alignment = .left
        clear.font = .systemFont(ofSize: 12)
        clear.attributedTitle = NSAttributedString(string: "Clear finished chats", attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        clear.hoverFill = true
        clear.toolTip = "Remove the finished chats"
        clear.target = self
        clear.action = #selector(cleared)
        clear.isHidden = true
        empty.font = .systemFont(ofSize: 13)
        empty.textColor = .secondaryLabelColor
        empty.setAccessibilityElement(false)
        empty.isHidden = true
        for view in [magnifier, search, searchRule, scroll, empty, footerRule, clear] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // The panel is the card's own color, so a resolved raised tone covers the chat under it, and the shadow lifts it off the page.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = (NSColor.windowBackgroundColor.blended(withFraction: 0.08, of: .labelColor) ?? .windowBackgroundColor).cgColor
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.3
        layer?.shadowRadius = 16
        layer?.shadowOffset = NSSize(width: 0, height: -6)
        searchRule.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        footerRule.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
    }

    // A new open starts with an empty search, so a filter from last time never hides a chat, and no old row keeps its light.
    func show(_ items: [ChatHistory.Item], menuFor: ((String) -> NSMenu?)?, clearable: Bool, open: Bool) -> Bool {
        let fresh = open && !opened
        self.items = items
        self.menuFor = menuFor
        self.clearable = clearable
        if fresh {
            search.stringValue = ""
            selected = nil
        }
        if fresh || !open { list.reset() }
        opened = open
        isHidden = !open
        clear.isHidden = !clearable
        refresh()
        return fresh
    }

    func grow() {
        Motion.enter(self, name: "answerCard.history", scale: 0.97, duration: 0.15)
    }

    private func refresh() {
        groups = ChatHistory.groups(ChatHistory.filter(items, query: search.stringValue), now: Date(), calendar: .autoupdatingCurrent)
        let names = Set(groups.flatMap { $0.items.map(\.name) })
        list.show(groups, menuFor: menuFor)
        if let selected, !names.contains(selected) { self.selected = nil }
        list.selected = selected
        empty.isHidden = !groups.isEmpty || search.stringValue.isEmpty
        needsLayout = true
        onResize?()
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        magnifier.frame = NSRect(x: Self.side, y: (Self.searchHeight - 13) / 2, width: 13, height: 13)
        search.frame = NSRect(x: Self.side + 18, y: (Self.searchHeight - 20) / 2, width: max(0, width - Self.side * 2 - 18), height: 20)
        searchRule.frame = NSRect(x: 0, y: Self.searchHeight, width: width, height: 1)
        let foot = clearable ? Self.footerHeight + 1 : 0
        scroll.frame = NSRect(x: 0, y: Self.searchHeight + 1, width: width, height: max(0, bounds.height - Self.searchHeight - 1 - foot))
        list.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: list.contentHeight)
        empty.frame = NSRect(x: Self.side, y: Self.searchHeight + 7, width: max(0, width - Self.side * 2), height: 17)
        if clearable {
            footerRule.frame = NSRect(x: 0, y: bounds.height - Self.footerHeight - 1, width: width, height: 1)
            clear.frame = NSRect(x: Self.side - 6, y: bounds.height - Self.footerHeight + 2, width: width - Self.side * 2 + 12, height: 28)
        }
    }

    // The card is only as tall as its rows, up to the panel's own limit, and the rows scroll past it.
    func height(limit: CGFloat) -> CGFloat {
        var content: CGFloat = 6
        for group in groups { content += Self.groupHeight + CGFloat(group.items.count) * Self.rowHeight }
        if groups.isEmpty, !search.stringValue.isEmpty { content = 24 }
        let foot = clearable ? Self.footerHeight + 1 : 0
        let full = Self.searchHeight + 1 + content + foot
        let fixed = Self.searchHeight + 1 + foot + Self.rowHeight
        return min(max(full, fixed), limit)
    }

    func focus() -> Bool {
        guard let window, !isHidden else { return false }
        let focused = window.makeFirstResponder(search)
        // A search box wants no squiggles or substitutions, and the field editor carries those settings.
        if let editor = search.currentEditor() as? NSTextView {
            editor.isContinuousSpellCheckingEnabled = false
            editor.isGrammarCheckingEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
        }
        return focused
    }

    // The keyboard's selection takes the hover fill, so the row the user would open reads as the one under the pointer.
    func step(_ offset: Int) {
        let order = groups.flatMap { $0.items.map(\.name) }
        guard !order.isEmpty else { return }
        let at = selected.flatMap { order.firstIndex(of: $0) }
        let next = order[min(order.count - 1, max(0, (at ?? (offset > 0 ? -1 : order.count)) + offset))]
        selected = next
        list.selected = next
        if let row = list.rows[next] { row.scrollToVisible(row.bounds) }
    }

    func openSelected() {
        guard let selected, groups.contains(where: { $0.items.contains { $0.name == selected } }) else { return }
        onOpen?(selected)
    }

    func pointer(_ inWindow: NSPoint) {
        guard !isHidden else { return }
        list.pointer(inWindow)
    }

    // A scroll moves rows under a still pointer, so the same point is read again against the rows' new places.
    @objc private func clipMoved() {
        list.rehover()
        onResize?()
    }

    @objc private func cleared() { onClear?() }

    func controlTextDidChange(_ note: Notification) {
        selected = nil
        refresh()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            step(1)
        case #selector(NSResponder.moveUp(_:)):
            step(-1)
        case #selector(NSResponder.insertNewline(_:)):
            openSelected()
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
        default:
            return false
        }
        return true
    }
}

// The rows and their group headers, with one row lit from a single tracking area so a scroll leaves no row lit behind.
@MainActor
final class HistoryList: NSView {
    private(set) var rows: [String: ChatHistoryRow] = [:]
    private var labels: [NSTextField] = []
    private(set) var groups: [ChatHistory.Group] = []
    private var lastPoint: NSPoint?
    var onOpen: ((String) -> Void)?
    var selected: String? {
        didSet { for (name, row) in rows { row.selected = name == selected } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(_ next: [ChatHistory.Group], menuFor: ((String) -> NSMenu?)?) {
        groups = next
        let names = Set(next.flatMap { $0.items.map(\.name) })
        for (name, row) in rows where !names.contains(name) {
            row.removeFromSuperview()
            rows[name] = nil
        }
        for group in next {
            for item in group.items {
                let row = rows[item.name] ?? {
                    let made = ChatHistoryRow(name: item.name)
                    made.onOpen = { [weak self] in self?.onOpen?(item.name) }
                    addSubview(made)
                    rows[item.name] = made
                    return made
                }()
                row.show(title: item.title, mark: item.mark)
                row.menuProvider = menuFor.map { build in { build(item.name) } }
                row.selected = item.name == selected
            }
        }
        while labels.count < next.count {
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: 11, weight: .medium)
            label.textColor = .secondaryLabelColor
            label.setAccessibilityElement(false)
            addSubview(label)
            labels.append(label)
        }
        while labels.count > next.count { labels.removeLast().removeFromSuperview() }
        for (label, group) in zip(labels, next) { label.stringValue = group.title }
        needsLayout = true
    }

    var contentHeight: CGFloat {
        var y: CGFloat = 6
        for group in groups { y += HistoryMenu.groupHeight + CGFloat(group.items.count) * HistoryMenu.rowHeight }
        return y
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 4
        for (group, label) in zip(groups, labels) {
            label.frame = NSRect(x: HistoryMenu.side, y: y + 4, width: max(0, bounds.width - HistoryMenu.side * 2), height: 16)
            y += HistoryMenu.groupHeight
            for item in group.items {
                rows[item.name]?.frame = NSRect(x: 6, y: y, width: max(0, bounds.width - 12), height: HistoryMenu.rowHeight)
                y += HistoryMenu.rowHeight
            }
        }
    }

    override func mouseMoved(with event: NSEvent) { pointer(event.locationInWindow) }
    override func mouseEntered(with event: NSEvent) { pointer(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { light(nil) }

    func pointer(_ inWindow: NSPoint) {
        lastPoint = inWindow
        light(row(at: inWindow)?.name)
    }

    func rehover() {
        guard let lastPoint else { return }
        light(row(at: lastPoint)?.name)
    }

    func reset() {
        lastPoint = nil
        selected = nil
        for (_, row) in rows { row.hovering = false }
    }

    private func light(_ name: String?) {
        for (key, row) in rows { row.hovering = key == name }
    }

    private func row(at inWindow: NSPoint) -> ChatHistoryRow? {
        guard !isHiddenOrHasHiddenAncestor else { return nil }
        let point = convert(inWindow, from: nil)
        return rows.values.first { !$0.isHidden && $0.frame.contains(point) }
    }

    override func mouseDown(with event: NSEvent) {
        guard let row = row(at: event.locationInWindow) else { return }
        onOpen?(row.name)
    }
}

// One chat: its title, the one mark its state gives it, and the ⋯ that opens its menu under the pointer.
@MainActor
final class ChatHistoryRow: NSView {
    let name: String
    private let label = FadingLabel(labelWithString: "")
    private let check = NSImageView()
    private let failed = NSImageView()
    private let paused = NSImageView()
    private let spinner = StatusIcon()
    private let dot = Dot()
    private let needs = NSTextField(labelWithString: "Needs you")
    let more = MenuButton(title: "", chevron: false)
    private(set) var mark: ChatHistory.Mark?
    var onOpen: (() -> Void)?
    private static let moreSize: CGFloat = 18
    private static let slot: CGFloat = 20

    var menuProvider: (() -> NSMenu?)? {
        didSet { more.itemsProvider = menuProvider }
    }

    var hovering = false { didSet { refresh() } }
    var selected = false { didSet { refresh() } }
    var showsMore: Bool { (hovering || selected) && menuProvider != nil }
    var title: String { label.stringValue }
    var needsYou: Bool { mark == .needsYou }
    var spins: Bool { spinner.spins }

    init(name: String) {
        self.name = name
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byClipping
        label.setAccessibilityElement(false)
        check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Shown")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        check.contentTintColor = .secondaryLabelColor
        check.setAccessibilityElement(false)
        failed.image = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: "Failed")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        failed.contentTintColor = .systemRed
        failed.setAccessibilityElement(false)
        paused.image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: "You have the page")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        paused.contentTintColor = .secondaryLabelColor
        paused.setAccessibilityElement(false)
        spinner.image = NSImage(systemSymbolName: "progress.indicator", accessibilityDescription: "Running")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        spinner.contentTintColor = .labelColor
        spinner.setAccessibilityElement(false)
        needs.font = .systemFont(ofSize: 11, weight: .medium)
        needs.textColor = .systemOrange
        needs.setAccessibilityElement(false)
        more.symbol = "ellipsis"
        more.bare = true
        more.tint = .secondaryLabelColor
        more.toolTip = "Chat Menu"
        more.setAccessibilityLabel("Chat Menu")
        more.isHidden = true
        for view in [label, check, failed, paused, spinner, dot, needs, more] as [NSView] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(name)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === more || hit.isDescendant(of: more) ? hit : self
    }
    override func mouseDown(with event: NSEvent) { onOpen?() }
    override func accessibilityPerformPress() -> Bool {
        onOpen?()
        return true
    }

    func show(title text: String, mark: ChatHistory.Mark?) {
        label.stringValue = text
        toolTip = text
        setAccessibilityLabel(text)
        self.mark = mark
        needsLayout = true
        refresh()
    }

    private func refresh() {
        let shows = showsMore
        if more.isHidden != !shows {
            more.isHidden = !shows
            needsLayout = true
        }
        check.isHidden = mark != .check || shows
        failed.isHidden = mark != .failed || shows
        paused.isHidden = mark != .paused || shows
        spinner.isHidden = mark != .running || shows
        spinner.spins = mark == .running
        needs.isHidden = mark != .needsYou
        // A needs-you row keeps its words and its dot when the pointer lands, so only the other marks give way to ⋯.
        dot.color = mark == .needsYou ? .systemOrange : mark == .unread ? .controlAccentColor
            : mark == .task ? .secondaryLabelColor : nil
        dot.isHidden = mark != .needsYou && (mark != .unread || shows) && (mark != .task || shows)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering || selected else { return }
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func layout() {
        super.layout()
        let pad = HistoryMenu.side
        let shows = showsMore
        let moreWidth = shows ? Self.moreSize : 0
        if shows {
            more.frame = NSRect(x: bounds.width - pad - Self.moreSize, y: (bounds.height - Self.moreSize) / 2,
                                width: Self.moreSize, height: Self.moreSize)
        }
        // A needs-you row says so in words, so its dot, label and ⋯ share the trailing end.
        var trailing: CGFloat = pad + moreWidth + (shows ? 6 : 0)
        if mark == .needsYou {
            // A label's cell draws 2 pt in from each side, so its box comes from the cell's own measure.
            let width = ceil(needs.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 1_000, height: 100)).width
                             ?? needs.intrinsicContentSize.width) + 2
            needs.frame = NSRect(x: bounds.width - trailing - width, y: (bounds.height - 14) / 2, width: width, height: 14)
            dot.frame = NSRect(x: needs.frame.minX - 4 - 7, y: (bounds.height - 7) / 2, width: 7, height: 7)
            trailing += width + 11
        } else if shows {
            trailing += 2
        } else {
            let slot = Self.slot
            let mid = bounds.width - pad - slot / 2
            for view in [check, failed, paused, spinner] as [NSView] {
                view.frame = NSRect(x: mid - 7, y: (bounds.height - 16) / 2, width: 14, height: 16)
            }
            let size: CGFloat = mark == .task ? 6 : 7
            dot.frame = NSRect(x: mid - size / 2, y: (bounds.height - size) / 2, width: size, height: size)
            trailing += slot
        }
        label.frame = NSRect(x: pad, y: (bounds.height - 17) / 2, width: max(0, bounds.width - pad - trailing - 8), height: 17)
    }
}
