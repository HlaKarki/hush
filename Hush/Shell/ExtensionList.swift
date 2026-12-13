import AppKit

// The puzzle button's list: every extension of the shown Space with a switch for its toolbar button, then Manage and Find.
// A private window adds the extensions that are off there, each with a Turn On button.
@MainActor
final class ExtensionList: RaisedCard {
    static let width: CGFloat = 300
    static let pad: CGFloat = 6
    static let rowHeight: CGFloat = 38
    static let fixedHeight: CGFloat = 32
    static let headerHeight: CGFloat = 20
    static let ruleSpace: CGFloat = 11
    static let side: CGFloat = 8

    var onRun: ((String) -> Void)?
    var onPin: ((String, Bool) -> Void)?
    var onPrivate: ((String) -> Bool)?
    var onManage: (() -> Void)?
    var onStore: (() -> Void)?
    var onClosed: (() -> Void)?
    var canFind = true

    private(set) var rows: [ExtensionRow] = []
    private(set) var offRows: [OffRow] = []
    let manage = ListRow(icon: 15)
    let store = ListRow(icon: 15)
    let header = NSTextField(labelWithString: "Off in private windows")
    private let rules = [ListRule(), ListRule()]
    private weak var anchor: NSView?
    private weak var root: NSView?
    private var order: [String] = []
    private var offOrder: [String] = []
    private var turnedOn: Set<String> = []

    init() {
        super.init(radius: 13)
        isHidden = true
        fixed(manage, symbol: "gearshape", title: "Manage Extensions", action: #selector(AppController.manageExtensions(_:))) { $0.onManage?() }
        fixed(store, symbol: "plus", title: "Find Extensions", action: #selector(AppController.findExtensions(_:))) { $0.onStore?() }
        header.font = .systemFont(ofSize: 11.5, weight: .semibold)
        header.textColor = .tertiaryLabelColor
        header.isHidden = true
        addSubview(header)
        rules.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func fixed(_ row: ListRow, symbol: String, title: String, action: Selector, _ run: @escaping (ExtensionList) -> Void) {
        row.fill(symbol: symbol, title: title)
        row.toolTip = MenuCommands.tip(title, action)
        row.onClick = { [weak self] in
            guard let self else { return }
            run(self)
            dismiss()
        }
        addSubview(row)
    }

    // Pinned icons first in their order, which is how the toolbar lays them out, then the rest.
    static func ordered(_ actions: [ExtensionAction]) -> [ExtensionAction] {
        actions.filter { $0.pinned != nil }.sorted { $0.pinned! < $1.pinned! } + actions.filter { $0.pinned == nil }
    }

    var shown: Bool { !isHidden }

    func show(_ actions: [ExtensionAction], off: [ExtensionAction], under anchor: NSView, in root: NSView) {
        self.anchor = anchor
        self.root = root
        order = Self.ordered(actions).map(\.id)
        offOrder = off.map(\.id)
        turnedOn = []
        fill(actions, off: off)
        isHidden = false
        place()
        Motion.enter(self, name: "extensionList", scale: 0.97, duration: 0.18)
    }

    func dismiss() {
        guard shown else { return }
        isHidden = true
        manage.clearHover()
        store.clearHover()
        turnedOn = []
        onClosed?()
    }

    func update(_ actions: [ExtensionAction], off: [ExtensionAction]) {
        guard shown else { return }
        fill(actions, off: off)
        place()
    }

    // Rows keep the order the list opened with, so a row never moves under the pointer when a switch flips.
    private func fill(_ actions: [ExtensionAction], off: [ExtensionAction]) {
        let listed = actions.filter { !turnedOn.contains($0.id) }
        let ids = listed.map(\.id)
        order = order.filter(ids.contains) + ids.filter { !order.contains($0) }
        let next = listed.sorted { order.firstIndex(of: $0.id)! < order.firstIndex(of: $1.id)! }
        if next.map(\.id) == rows.map(\.id) {
            for (row, action) in zip(rows, next) { row.show(action) }
        } else {
            rows.forEach { $0.removeFromSuperview() }
            rows = next.map { action in
                let row = ExtensionRow()
                row.show(action)
                row.onRun = { [weak self] id in
                    self?.onRun?(id)
                    self?.dismiss()
                }
                row.onPin = { [weak self] id, on in self?.onPin?(id, on) }
                addSubview(row)
                return row
            }
        }
        fillOff(off)
        needsLayout = true
    }

    // A row turned on since the list opened keeps its place and shows its reload line, so nothing under it moves.
    private func fillOff(_ off: [ExtensionAction]) {
        let here = Dictionary(off.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        offOrder = offOrder.filter { here[$0] != nil || turnedOn.contains($0) } + off.map(\.id).filter { !offOrder.contains($0) }
        let old = Dictionary(offRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        offRows = offOrder.compactMap { id in
            if let row = old[id] {
                if let action = here[id] { row.show(action) }
                return row
            }
            guard let action = here[id] else { return nil }
            let row = OffRow()
            row.show(action)
            row.onTurnOn = { [weak self, weak row] id in
                guard let self, let row, onPrivate?(id) == true else { return }
                turnedOn.insert(id)
                row.turnedOn = true
                needsLayout = true
            }
            addSubview(row)
            return row
        }
        old.values.filter { row in !offRows.contains { $0 === row } }.forEach { $0.removeFromSuperview() }
        header.isHidden = offRows.isEmpty
    }

    private var contentHeight: CGFloat {
        var height = Self.pad * 2 + Self.fixedHeight * (canFind ? 2 : 1)
        var groups = 1
        if !rows.isEmpty {
            height += CGFloat(rows.count) * Self.rowHeight
            groups += 1
        }
        if !offRows.isEmpty {
            height += Self.headerHeight + CGFloat(offRows.count) * Self.rowHeight
            groups += 1
        }
        return height + CGFloat(groups - 1) * Self.ruleSpace
    }

    // The right edge sits on the button's, and the window keeps the list inside it.
    private func place() {
        guard let anchor, let root, anchor.window != nil else { return }
        let box = anchor.convert(anchor.bounds, to: root)
        let height = contentHeight
        let x = min(max(box.maxX - Self.width, 8), max(root.bounds.width - Self.width - 8, 8))
        let drop = root.isFlipped ? box.maxY + 6 : box.minY - 6 - height
        let y = root.isFlipped ? min(drop, max(root.bounds.height - height - 8, 8)) : max(drop, 8)
        frame = NSRect(x: x, y: y, width: Self.width, height: height)
        needsLayout = true
    }

    // The card is not flipped, so each y counts from its top.
    override func layout() {
        super.layout()
        let inner = bounds.width - Self.pad * 2
        let at = { (top: CGFloat, height: CGFloat) in NSRect(x: Self.pad, y: self.bounds.height - top - height, width: inner, height: height) }
        var top = Self.pad
        var used = 0
        rules.forEach { $0.isHidden = true }
        let rule = {
            let line = self.rules[used]
            line.isHidden = false
            line.frame = NSRect(x: Self.pad + Self.side, y: self.bounds.height - top - 6, width: inner - Self.side * 2, height: 1)
            used += 1
            top += Self.ruleSpace
        }
        for row in rows {
            row.frame = at(top, Self.rowHeight)
            top += Self.rowHeight
        }
        if !offRows.isEmpty {
            if top > Self.pad { rule() }
            let words = ceil(header.intrinsicContentSize.height)
            header.frame = NSRect(x: Self.pad + Self.side, y: bounds.height - top - 4 - words, width: inner - Self.side * 2, height: words)
            top += Self.headerHeight
            for row in offRows {
                row.frame = at(top, Self.rowHeight)
                top += Self.rowHeight
            }
        }
        if top > Self.pad { rule() }
        manage.frame = at(top, Self.fixedHeight)
        store.isHidden = !canFind
        if canFind { store.frame = at(top + Self.fixedHeight, Self.fixedHeight) }
    }
}

// A row that lights a fill under the pointer and runs on a click.
@MainActor
class ListRow: HoverView {
    override class var trackingActive: NSTrackingArea.Options { .activeInActiveApp }
    var onClick: (() -> Void)?
    var clickable = true { didSet { needsDisplay = true } }
    let label = NSTextField(labelWithString: "")
    let icon = NSImageView()
    private let side: CGFloat

    init(icon side: CGFloat) {
        self.side = side
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        icon.contentTintColor = .secondaryLabelColor
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.cell?.usesSingleLineMode = true
        addSubview(icon)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = hovered && clickable ? RowFill.hover.color(in: self) : nil
    }

    override func mouseDown(with event: NSEvent) {
        if clickable { onClick?() }
    }

    func fill(symbol: String, title: String) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
        label.stringValue = title
        needsLayout = true
    }

    // The words start 10 pt after the icon and stop at `right`.
    func place(textRight right: CGFloat) {
        icon.frame = NSRect(x: ExtensionList.side, y: (bounds.height - side) / 2, width: side, height: side)
        let height = ceil(label.intrinsicContentSize.height)
        let left = ExtensionList.side + side + 10
        label.frame = NSRect(x: left, y: (bounds.height - height) / 2, width: max(0, right - left), height: height)
    }

    // A row takes every click but the ones on its switch or button, so its words and icon never swallow one.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSSwitch || hit is TurnOnButton ? hit : self
    }

    // Puts the controls at the right and returns where the words must stop.
    func arrange() -> CGFloat { bounds.width - ExtensionList.side }

    override func layout() {
        super.layout()
        place(textRight: arrange())
    }
}

// One extension: its icon, name, whether it is in the toolbar, and the switch that puts it there.
@MainActor
final class ExtensionRow: ListRow {
    var onRun: ((String) -> Void)?
    var onPin: ((String, Bool) -> Void)?
    private(set) var id = ""
    private(set) var enabled = true
    let note = NSTextField(labelWithString: "")
    let toggle = FirstClickSwitch()

    init() {
        super.init(icon: 22)
        note.font = .systemFont(ofSize: 11.5)
        note.textColor = .tertiaryLabelColor
        toggle.controlSize = .small
        toggle.target = self
        toggle.action = #selector(flipped)
        addSubview(note)
        addSubview(toggle)
        onClick = { [weak self] in
            guard let self else { return }
            onRun?(id)
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ action: ExtensionAction) {
        id = action.id
        enabled = action.enabled
        clickable = action.enabled
        label.stringValue = action.name
        note.stringValue = action.pinned == nil ? "" : "In toolbar"
        toggle.state = action.pinned == nil ? .off : .on
        toggle.setAccessibilityLabel("Show \(action.name) in Toolbar")
        let drawn = action.icon?.copy() as? NSImage
        drawn?.size = NSSize(width: 22, height: 22)
        icon.image = drawn ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)
        icon.contentTintColor = drawn?.isTemplate == false ? nil : .secondaryLabelColor
        icon.alphaValue = action.enabled ? 1 : 0.4
        label.alphaValue = action.enabled ? 1 : 0.4
        needsLayout = true
    }

    @objc private func flipped() { onPin?(id, toggle.state == .on) }

    override func arrange() -> CGFloat {
        let size = toggle.intrinsicContentSize
        toggle.frame = NSRect(x: bounds.width - ExtensionList.side - size.width, y: (bounds.height - size.height) / 2,
                              width: size.width, height: size.height)
        let words = note.stringValue.isEmpty ? 0 : ceil(note.attributedStringValue.size().width) + 2
        let height = ceil(note.intrinsicContentSize.height)
        let left = toggle.frame.minX - 10 - words
        note.frame = NSRect(x: left, y: (bounds.height - height) / 2, width: words, height: height)
        return left - 10
    }
}

// An extension that is off in this private window: its Turn On button, then a line telling the page to reload.
@MainActor
final class OffRow: ListRow {
    var onTurnOn: ((String) -> Void)?
    private(set) var id = ""
    let button = TurnOnButton()
    let line = NSTextField(labelWithString: "Reload this page to use it here.")
    var turnedOn = false {
        didSet {
            button.isHidden = turnedOn
            line.isHidden = !turnedOn
            needsLayout = true
        }
    }

    init() {
        super.init(icon: 22)
        clickable = false
        line.font = .systemFont(ofSize: 11.5)
        line.textColor = .tertiaryLabelColor
        line.lineBreakMode = .byTruncatingTail
        line.isHidden = true
        button.onClick = { [weak self] in
            guard let self else { return }
            onTurnOn?(id)
        }
        addSubview(line)
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ action: ExtensionAction) {
        id = action.id
        label.stringValue = action.name
        button.setAccessibilityLabel("Turn On \(action.name)")
        let drawn = action.icon?.copy() as? NSImage
        drawn?.size = NSSize(width: 22, height: 22)
        icon.image = drawn ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)
        icon.contentTintColor = drawn?.isTemplate == false ? nil : .secondaryLabelColor
        needsLayout = true
    }

    override func arrange() -> CGFloat {
        let size = button.intrinsicContentSize
        button.frame = NSRect(x: bounds.width - ExtensionList.side - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        return turnedOn ? bounds.width - ExtensionList.side : button.frame.minX - 10
    }

    override func layout() {
        super.layout()
        guard turnedOn else { return }
        let height = ceil(line.intrinsicContentSize.height)
        let name = ceil(label.intrinsicContentSize.height)
        let top = (bounds.height - name - height) / 2
        let left = label.frame.minX
        label.frame.origin.y = top
        line.frame = NSRect(x: left, y: top + name, width: max(0, bounds.width - ExtensionList.side - left), height: height)
    }
}

// A small plain button that fills on hover and takes the first click.
@MainActor
final class TurnOnButton: HoverView {
    var onClick: (() -> Void)?
    private let words = NSTextField(labelWithString: "Turn On")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        words.font = .systemFont(ofSize: 12, weight: .semibold)
        addSubview(words)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(words.attributedStringValue.size().width) + 22, height: 24) }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hovered ? 0.16 : 0.1).cgColor
    }

    override func layout() {
        super.layout()
        let size = words.cell?.cellSize ?? .zero
        words.frame = NSRect(x: (bounds.width - ceil(size.width)) / 2, y: (bounds.height - ceil(size.height)) / 2, width: ceil(size.width), height: ceil(size.height))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

@MainActor
final class FirstClickSwitch: NSSwitch {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class ListRule: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
