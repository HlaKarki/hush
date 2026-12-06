import AppKit
import HushCore

// Arc's command bar: a field and its rows over the page. The view covers the whole window, so a click anywhere outside
// the panel closes it.
@MainActor
final class CommandBar: NSView, NSTextFieldDelegate {
    private static let fieldHeight: CGFloat = 60
    private static let rowHeight: CGFloat = 48
    private static let footerHeight: CGFloat = 40
    static let inset: CGFloat = 12
    private static let rowsPad: CGFloat = 10
    private static let tileWidth: CGFloat = 76
    private static let tileGap: CGFloat = 12
    private static let tileTop: CGFloat = 16
    private static let tileRowHeight: CGFloat = tileTop + 72
    private static let tileStep: CGFloat = tileWidth + tileGap
    static let placeholder = "Search or enter address"

    let field = LineField(string: "")
    let panel = CommandPanel(radius: 16, shadow: 40)
    private let glass = NSImageView()
    private(set) var rowViews: [CommandRowView] = []
    private var model = CommandBarModel()
    var rows: [CommandRow] { model.rows }
    var selected: Int { model.selected }
    private(set) var tileViews: [TileButton] = []
    private var allTiles: [EmptyCard.Tile] = []
    private var shownTiles: [EmptyCard.Tile] = []
    var onTile: ((String) -> Void)?
    var typed: String { model.typed }
    var fill: String { model.fill }
    private var deleting = false
    // A delete key sets the flag, so the engine skips filling in that text.
    var onText: ((String, Bool) -> Void)?
    // A nil row means the rows on screen were built for older text.
    var onChoose: ((CommandRow?, String) -> Void)?
    var onClose: (() -> Void)?
    var onRemove: ((CommandRow) -> Void)?
    var loadIcon: ((CommandRow, @escaping (NSImage) -> Void) -> Void)?
    var siteFor: ((String) -> SearchSite?)?
    var actionsFor: ((CommandRow) -> [CommandAction])?
    var onAction: ((CommandAction.Kind, CommandRow) -> Void)?
    var onBlocked: ((String) -> Void)?
    let footer = CommandFooter()
    let actionPanel = ActionPanel()
    // The selected row's actions, whose first one the footer shows.
    private(set) var actions: [CommandAction] = []
    // The engine can send new rows while the panel shows, so the panel closes once the selected row is another one.
    private var actionsRow: CommandRow.Action?
    weak var pageCard: NSView?
    weak var toast: Toast?
    // While a site shows in the pill, what the user types searches that site.
    private(set) var site: SearchSite?
    let pill = SitePill()
    private var typedBeforeSite = ""
    private var placeholderBeforeSite = CommandBar.placeholder
    // The engine answers in steps, so this holds the text its last step answered and a missing row can be told from a late one.
    var answered: String?

    // An engine's last answer can land after the user emptied the text or closed the bar, so only one for the text the bar holds now counts.
    func markAnswered(_ text: String) {
        guard typed == text else { return Log.line("command bar dropped a last answer for text it no longer shows") }
        answered = text
    }

    init() {
        super.init(frame: .zero)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 18)
        glass.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        glass.contentTintColor = .tertiaryLabelColor
        field.placeholderString = Self.placeholder
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        pill.isHidden = true
        footer.isHidden = true
        footer.primary.onClick = { [weak self] in self?.run(.choose) }
        footer.actions.onClick = { [weak self] in self?.toggleActions() }
        actionPanel.onRun = { [weak self] action in self?.run(action.kind) }
        panel.addSubview(glass)
        panel.addSubview(pill)
        panel.addSubview(field)
        panel.addSubview(footer)
        addSubview(panel)
        addSubview(actionPanel)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // The bar draws no dim, so a toast's button shows through its bare space and must take its own click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let toast, let at = toast.superview?.convert(point, from: superview), toast.hitTest(at) != nil { return nil }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !panel.frame.contains(point) { onClose?() }
    }

    func reset() {
        closeActions()
        if site != nil {
            site = nil
            pill.isHidden = true
            field.placeholderString = placeholderBeforeSite
        }
        field.stringValue = ""
        allTiles = []
        model.reset()
        rebuildRows()
    }

    struct Kept {
        let text: String
        let site: String?
    }

    var kept: Kept { Kept(text: model.typed, site: site?.keyword) }

    // The caret goes to the end, so typing picks up where the user left off.
    func restore(_ kept: Kept) {
        if let keyword = kept.site { enterSite(keyword) }
        field.stringValue = kept.text
        field.currentEditor()?.selectedRange = NSRange(location: (kept.text as NSString).length, length: 0)
        model.edit(kept.text, deleting: false)
        onText?(model.typed, model.preventInline)
    }

    func show(_ next: [CommandRow], tiles: [EmptyCard.Tile] = [], for text: String) {
        guard model.show(next, for: text, tiles: min(fitting, tiles.count)) else { return }
        allTiles = tiles
        rebuildRows()
        showFill()
    }

    // The user may have moved the caret or accepted the fill, so this only writes over what the user typed or an older selected fill.
    private func showFill() {
        guard let editor = field.currentEditor() else { return }
        let shown = editor.string as NSString
        let typed = model.typed as NSString
        let caret = editor.selectedRange
        let atTyped = shown.isEqual(to: model.typed) && caret.location == typed.length
        let overFill = caret.length > 0 && NSMaxRange(caret) == shown.length && caret.location == typed.length
        guard atTyped || overFill else { return }
        let next = model.typed + model.fill
        if !shown.isEqual(to: next) { editor.string = next }
        editor.selectedRange = NSRange(location: typed.length, length: (next as NSString).length - typed.length)
    }

    // The row views stay and take the next rows by place, so a typed letter changes what a row says and keeps its icon when it is the same page.
    private func rebuildRows() {
        for (offset, row) in model.rows.enumerated() {
            let view: CommandRowView
            let fresh: Bool
            if offset < rowViews.count {
                view = rowViews[offset]
                fresh = view.show(row)
            } else {
                view = CommandRowView(row: row)
                view.onClick = { [weak self] in self?.choose(offset) }
                view.onRemove = { [weak self] in _ = self?.remove(at: offset) }
                panel.addSubview(view)
                rowViews.append(view)
                fresh = true
            }
            // A late icon for a row that has since shown another page is dropped.
            if fresh { loadIcon?(row) { [weak view] image in if view?.row.action == row.action { view?.favicon = image } } }
        }
        while rowViews.count > model.rows.count { rowViews.removeLast().removeFromSuperview() }
        syncTiles()
        refreshSelection()
        needsLayout = true
    }

    private var panelWidth: CGFloat {
        let area = pageCard.map { convert($0.bounds, from: $0) } ?? bounds
        return min(720, area.width - 48)
    }

    private var fitting: Int { max(0, Int((panelWidth - 2 * Self.inset + Self.tileGap) / Self.tileStep)) }

    private func syncTiles() {
        let want = Array(allTiles.prefix(model.tiles))
        if want != shownTiles {
            tileViews.forEach { $0.removeFromSuperview() }
            tileViews = want.map { tile in
                let view = TileButton(id: tile.id, title: tile.title, icon: tile.icon, width: Self.tileWidth)
                view.target = self
                view.action = #selector(tileClicked(_:))
                view.refusesFirstResponder = true
                panel.addSubview(view)
                return view
            }
            shownTiles = want
        }
        for (offset, view) in tileViews.enumerated() { view.picked = offset == model.tile }
    }

    @objc private func tileClicked(_ sender: TileButton) { onTile?(sender.id) }

    func pointer(_ inWindow: NSPoint) {
        for view in rowViews as [HoverView] + actionPanel.rowViews + [footer.primary, footer.actions] { view.pointer(inWindow) }
    }

    private func refreshSelection() {
        for (offset, view) in rowViews.enumerated() { view.selected = model.tile == nil && offset == selected }
        for (offset, view) in tileViews.enumerated() { view.picked = offset == model.tile }
        let row = model.tile == nil && rows.indices.contains(selected) ? rows[selected] : nil
        actions = row.map { actionsFor?($0) ?? [] } ?? []
        footer.primary.title = actions.first?.title ?? ""
        footer.primary.isHidden = actions.isEmpty
        if row?.action != actionsRow { closeActions() }
    }

    func toggleActions() {
        guard actionPanel.isHidden else { return closeActions() }
        guard model.tile == nil, rows.indices.contains(selected), !actions.isEmpty else {
            onBlocked?(Self.noRow)
            return
        }
        actionsRow = rows[selected].action
        actionPanel.show(actions, title: rows[selected].title)
        needsLayout = true
    }

    func closeActions() {
        actionsRow = nil
        actionPanel.isHidden = true
    }

    private static let noRow = "Type to find a row first"

    // A blocked key says why in a toast instead of falling through, so Shift+Cmd+C never copies the page. A beep goes unnoticed on a muted Mac.
    private func run(_ kind: CommandAction.Kind) {
        guard model.tile == nil, rows.indices.contains(selected), let action = actions.first(where: { $0.kind == kind }) else {
            Log.line("command bar \(kind.rawValue) blocked with no row")
            onBlocked?(Self.noRow)
            return
        }
        let row = rows[selected]
        Log.line("command bar \(kind.rawValue) \(action.blocked == nil ? "ran" : "blocked") on a \(row.kind.rawValue) row")
        if let reason = action.blocked {
            onBlocked?(reason)
            return
        }
        closeActions()
        switch kind {
        case .choose: choose(selected)
        case .remove: if !remove(at: selected) { onBlocked?("Only history rows can be removed") }
        case .jump, .split, .copy: onAction?(kind, row)
        }
    }

    // The window asks the bar before the main menu, so these keys act on the selected row while the bar shows.
    func keyEquivalent(_ event: NSEvent) -> Bool {
        guard !isHidden, event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command, key == "k" {
            toggleActions()
        } else if flags == .command, event.keyCode == 36 || event.keyCode == 76 {
            run(.split)
        } else if flags == [.command, .shift], key == "c" {
            run(.copy)
        } else if flags == .control, key == "x" {
            run(.remove)
        } else {
            return false
        }
        return true
    }

    private func choose(_ index: Int) {
        model.select(index)
        if case .site(let keyword) = model.choice()?.action { return enterSite(keyword) }
        onChoose?(model.choice(), field.stringValue)
    }

    // False when the row is one the engine can't forget.
    private func remove(at index: Int) -> Bool {
        model.select(index)
        guard let row = model.remove() else { return false }
        rebuildRows()
        showFill()
        onRemove?(row)
        return true
    }

    func hide(_ actions: [CommandRow.Action]) {
        model.hide(actions)
        rebuildRows()
        showFill()
    }

    private func enterSite(_ keyword: String) {
        guard site == nil, let found = siteFor?(keyword) else { return }
        typedBeforeSite = model.typed
        placeholderBeforeSite = field.placeholderString ?? CommandBar.placeholder
        site = found
        pill.title = found.name
        pill.isHidden = false
        field.placeholderString = "Search \(found.name)"
        field.stringValue = ""
        model.reset()
        rebuildRows()
        onText?("", true)
    }

    private func leaveSite() {
        guard site != nil else { return }
        site = nil
        pill.isHidden = true
        field.placeholderString = placeholderBeforeSite
        field.stringValue = typedBeforeSite
        field.currentEditor()?.selectedRange = NSRange(location: (typedBeforeSite as NSString).length, length: 0)
        needsLayout = true
        model.edit(typedBeforeSite, deleting: true)
        onText?(model.typed, model.preventInline)
    }

    override func layout() {
        super.layout()
        let area = pageCard.map { convert($0.bounds, from: $0) } ?? bounds
        let width = panelWidth
        let tileBlock = min(fitting, allTiles.count) != model.tileTotal ? refitTiles() : tileViews.isEmpty ? 0 : Self.tileRowHeight
        let listHeight = (rows.isEmpty ? (tileBlock > 0 ? 14 : 0) : CGFloat(rows.count) * Self.rowHeight + 2 * Self.rowsPad) + tileBlock
        let footerHeight = rows.isEmpty ? 0 : Self.footerHeight
        panel.frame = NSRect(x: area.midX - width / 2, y: area.minY + max(24, area.height * 0.24), width: width,
                             height: Self.fieldHeight + listHeight + footerHeight)
        footer.isHidden = rows.isEmpty
        footer.frame = NSRect(x: 0, y: Self.fieldHeight + listHeight, width: width, height: footerHeight)
        // Like Raycast's, the panel rises from the footer's Actions button, and drops below the bar when the rows are too few to hold it.
        if !actionPanel.isHidden {
            let height = actionPanel.fittingHeight
            let footerTop = panel.frame.minY + Self.fieldHeight + listHeight
            var y = footerTop - 6 - height
            if y < panel.frame.minY + Self.fieldHeight + 6 { y = panel.frame.maxY + 6 }
            actionPanel.frame = NSRect(x: panel.frame.maxX - ActionPanel.width - Self.inset, y: y, width: ActionPanel.width, height: height)
        }
        let fieldHeight = field.intrinsicContentSize.height
        var fieldX = Self.inset + CommandRowView.titleX
        glass.isHidden = !pill.isHidden
        glass.frame = NSRect(x: Self.inset + CommandRowView.iconMidX - 10, y: (Self.fieldHeight - 20) / 2, width: 20, height: 20)
        if !pill.isHidden {
            let size = pill.fittingSize
            pill.frame = NSRect(x: Self.inset + 8, y: (Self.fieldHeight - size.height) / 2, width: size.width, height: size.height)
            fieldX = pill.frame.maxX + 8
        }
        field.frame = NSRect(x: fieldX, y: (Self.fieldHeight - fieldHeight) / 2, width: width - 2 * Self.inset - fieldX, height: fieldHeight)
        for (offset, view) in tileViews.enumerated() {
            view.frame = NSRect(x: Self.inset + CGFloat(offset) * Self.tileStep, y: Self.fieldHeight + Self.tileTop, width: Self.tileWidth, height: 72)
        }
        for (offset, view) in rowViews.enumerated() {
            view.frame = NSRect(x: Self.inset, y: Self.fieldHeight + tileBlock + Self.rowsPad + CGFloat(offset) * Self.rowHeight,
                                width: width - 2 * Self.inset, height: Self.rowHeight)
        }
        panel.divider.frame = NSRect(x: 0, y: Self.fieldHeight, width: width, height: 1)
        panel.divider.isHidden = rows.isEmpty && tileViews.isEmpty
    }

    // A window resize changes how many tiles fit, so the count follows while the rows stay.
    private func refitTiles() -> CGFloat {
        model.setTiles(min(fitting, allTiles.count))
        syncTiles()
        refreshSelection()
        return tileViews.isEmpty ? 0 : Self.tileRowHeight
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ note: Notification) {
        model.edit(field.stringValue, deleting: deleting)
        deleting = false
        syncTiles()
        refreshSelection()
        needsLayout = true
        showFill()
        onText?(model.typed, model.preventInline)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // The field keeps the keyboard while the action panel shows, so the panel takes the arrows, Return and Escape from it.
        if !actionPanel.isHidden {
            switch selector {
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
                actionPanel.move(by: selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
                return true
            case #selector(NSResponder.insertNewline(_:)):
                if let action = actionPanel.chosen { run(action.kind) }
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                closeActions()
                return true
            default:
                break
            }
        }
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            model.moveDown()
            refreshSelection()
        case #selector(NSResponder.moveUp(_:)):
            model.moveUp()
            refreshSelection()
        case #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveRight(_:)):
            guard model.moveAlong(by: selector == #selector(NSResponder.moveRight(_:)) ? 1 : -1) else { return false }
            refreshSelection()
        case #selector(NSResponder.insertNewline(_:)):
            if let tile = model.tile, tileViews.indices.contains(tile) { onTile?(tileViews[tile].id) } else { choose(selected) }
        // AppKit hands Option+Return to the field as this command, never as a key equivalent.
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            run(.jump)
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
        // Tab never leaves the field. It searches a matched site, else takes the filled-in address, else steps through the rows.
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            let back = selector == #selector(NSResponder.insertBacktab(_:))
            let keyword = back ? nil : rows.lazy.compactMap { row -> String? in
                if case .site(let keyword) = row.action { keyword } else { nil }
            }.first
            if let keyword {
                enterSite(keyword)
            } else if !back, let whole = model.accept() {
                field.stringValue = whole
                field.currentEditor()?.selectedRange = NSRange(location: (whole as NSString).length, length: 0)
                onText?(whole, false)
            } else {
                model.move(by: back ? -1 : 1)
                refreshSelection()
            }
        // A where clause only guards a case's last pattern, so the empty site check sits inside the case.
        case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteWordBackward(_:)),
             #selector(NSResponder.deleteToBeginningOfLine(_:)),
             #selector(NSResponder.deleteBackwardByDecomposingPreviousCharacter(_:)):
            guard site == nil || !field.stringValue.isEmpty else {
                leaveSite()
                return true
            }
            deleting = true
            return false
        // Chrome on Mac removes a suggestion with Shift+Fn+Delete, and Shift+Delete stays a plain delete so a typo never removes one.
        case #selector(NSResponder.deleteForward(_:)) where (window as? HushWindow)?.keyDownFlags.contains(.shift) ?? false:
            guard model.tile == nil else {
                onBlocked?(Self.noRow)
                return true
            }
            guard remove(at: selected) else {
                deleting = true
                return false
            }
        case #selector(NSResponder.deleteForward(_:)), #selector(NSResponder.deleteWordForward(_:)),
             #selector(NSResponder.deleteToEndOfLine(_:)):
            deleting = true
            return false
        default:
            return false
        }
        return true
    }
}

@MainActor
final class CommandPanel: NSView {
    static let washBlend: CGFloat = 0.3
    static let washAlpha: CGFloat = 0.7
    static let pickAlpha: CGFloat = 0.3
    // The blur lives under the panel's hidden ancestors, so it costs nothing while no panel shows.
    let frost = NSVisualEffectView()
    let wash = NSView()
    let divider = NSView()
    var spaceTint: NSColor? {
        didSet { if spaceTint != oldValue { Self.redraw(self) } }
    }

    init(radius: CGFloat = 12, shadow: CGFloat = 24) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.borderWidth = 0.5
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = shadow
        layer?.shadowOffset = NSSize(width: 0, height: -shadow / 3)
        // A test window is never key and the user's can lose key while the bar shows, so the blur never follows the window.
        frost.material = .popover
        frost.blendingMode = .withinWindow
        frost.state = .active
        frost.wantsLayer = true
        frost.layer?.masksToBounds = true
        wash.wantsLayer = true
        wash.layer?.masksToBounds = true
        divider.wantsLayer = true
        addSubview(frost)
        addSubview(wash)
        addSubview(divider)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        frost.frame = bounds
        wash.frame = bounds
        shapeShadow()
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
        divider.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        wash.layer?.backgroundColor = Self.washColor(spaceTint).cgColor
        let radius = layer?.cornerRadius ?? 0
        frost.layer?.cornerRadius = radius
        wash.layer?.cornerRadius = radius
        shapeShadow()
    }

    // A clear layer casts no shadow of its own, so the shadow takes the panel's rounded shape.
    private func shapeShadow() {
        guard let layer, layer.shadowOpacity > 0 else { return }
        layer.shadowPath = CGPath(roundedRect: bounds, cornerWidth: layer.cornerRadius, cornerHeight: layer.cornerRadius, transform: nil)
    }

    // The window's color blends on a Space switch, so a shown panel's wash rides the same blend instead of jumping ahead.
    func tint(_ next: NSColor, blend: ShellView.Blend?, name: String) {
        let from = wash.layer.map { $0.presentation()?.backgroundColor ?? $0.backgroundColor } ?? nil
        spaceTint = next
        guard let blend, let layer = wash.layer, let from, !isHiddenOrHasHiddenAncestor else { return }
        var to = from
        effectiveAppearance.performAsCurrentDrawingAppearance { to = Self.washColor(next).cgColor }
        layer.backgroundColor = to
        let strips = Self.strips(in: self)
        switch blend {
        case .ease(let duration):
            Motion.recolor(layer, from: from, to: to, name: "\(name)Wash", duration: duration)
            if !strips.isEmpty { Motion.redraw(strips, name: "\(name)Fades", duration: duration) }
        case .spring(let velocity):
            Motion.respring(layer, from: from, to: to, velocity: velocity, name: "\(name)Wash")
            if !strips.isEmpty { Motion.redraw(strips, name: "\(name)Fades", duration: Motion.settleResponse) }
        }
    }

    // A cross-fade dips a view's children, so only the tinted views that draw alone fade with the wash.
    private static func strips(in view: NSView) -> [NSView] {
        (view is PanelTinted && view.subviews.isEmpty ? [view] : []) + view.subviews.flatMap { strips(in: $0) }
    }

    static func washColor(_ tint: NSColor?) -> NSColor {
        guard let tint else { return .windowBackgroundColor }
        let mixed = NSColor.windowBackgroundColor.blended(withFraction: washBlend, of: tint) ?? .windowBackgroundColor
        return mixed.withAlphaComponent(washAlpha)
    }

    static func enclosing(_ view: NSView) -> CommandPanel? {
        var next: NSView? = view
        while let at = next {
            if let panel = at as? CommandPanel { return panel }
            next = at.superview
        }
        return nil
    }

    // A swipe sends a tint on every step, so only the views that read it repaint and an open chat's text doesn't.
    private static func redraw(_ view: NSView) {
        if view is CommandPanel || view is PanelTinted { view.needsDisplay = true }
        view.subviews.forEach(redraw)
    }
}

@MainActor protocol PanelTinted: AnyObject {}

extension EdgeFade: PanelTinted {}
extension TileButton: PanelTinted {}

@MainActor
final class CommandRowView: HoverView, PanelTinted {
    static let iconMidX: CGFloat = 22
    static let titleX: CGFloat = 46
    private(set) var row: CommandRow
    // Two lit rows that touch read as one block, so the fill stops 1 pt short of the row's top and bottom while the whole row takes the click.
    private let back = NSView()
    var backLayer: CALayer? { back.layer }
    private let tile = NSView()
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    let remove = FirstClickButton()
    private(set) var keyCap: KeyCaps?
    var onClick: (() -> Void)?
    var onRemove: (() -> Void)?
    var selected = false {
        didSet {
            detail.textColor = selected ? .labelColor : .secondaryLabelColor
            needsDisplay = true
            showRemove()
        }
    }
    var favicon: NSImage? {
        didSet {
            guard let favicon else { return }
            icon.image = favicon
            icon.contentTintColor = nil
        }
    }

    private(set) var symbol = ""
    var shown: String { title.stringValue }

    init(row: CommandRow) {
        self.row = row
        super.init(frame: .zero)
        wantsLayer = true
        back.wantsLayer = true
        back.layer?.cornerRadius = 10
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 7
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 14, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.maximumNumberOfLines = 1
        detail.alignment = .right
        remove.imagePosition = .imageOnly
        remove.isBordered = false
        remove.hoverFill = true
        remove.contentTintColor = .secondaryLabelColor
        // The field keeps the keyboard, so typing goes on after a click on the X.
        remove.refusesFirstResponder = true
        remove.target = self
        remove.action = #selector(removeClicked)
        remove.isHidden = true
        for view in [back, tile, icon, title, detail, remove] as [NSView] { addSubview(view) }
        apply(row, keepingIcon: false)
    }

    // True when the row is another page than before, so its icon needs loading.
    func show(_ next: CommandRow) -> Bool {
        let moved = next.action != row.action
        apply(next, keepingIcon: !moved)
        return moved
    }

    private func apply(_ next: CommandRow, keepingIcon: Bool) {
        let capsChanged = next.key != row.key || keyCap == nil && next.key != nil
        row = next
        symbol = switch next.kind {
        case .search: "magnifyingglass"
        case .url: "globe"
        case .history: "clock"
        case .tab: "square.on.square"
        // A closed or archived tab is a page, so it takes the globe a tab row shows until its favicon loads.
        case .command: next.deletable ? "globe" : "command"
        case .site: "text.magnifyingglass"
        case .ask: "text.bubble"
        case .script: "scroll"
        }
        if !keepingIcon || favicon == nil {
            favicon = nil
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .regular))
            icon.contentTintColor = .secondaryLabelColor
        }
        title.attributedStringValue = TitleHost.text(next.title, host: next.host, size: 14, weight: .medium)
        detail.stringValue = next.detail
        remove.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: CommandAction.removeTitle(next))
        remove.toolTip = "\(CommandAction.removeTitle(next)) \(CommandAction.Kind.remove.shortcut)"
        if capsChanged {
            keyCap?.removeFromSuperview()
            keyCap = next.key.map { KeyCaps($0) }
            if let keyCap { addSubview(keyCap) }
        }
        showRemove()
        needsLayout = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === remove ? remove : self
    }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func hoverChanged() {
        needsDisplay = true
        showRemove()
    }

    var fill: RowFill? { selected ? .selected : hovered ? .hover : nil }

    @objc private func removeClicked() { onRemove?() }

    private func showRemove() {
        let shown = row.deletable && (selected || hovered)
        guard remove.isHidden == shown else { return }
        remove.isHidden = !shown
        needsLayout = true
    }

    override func layout() {
        super.layout()
        back.frame = bounds.insetBy(dx: 0, dy: 1)
        tile.frame = NSRect(x: Self.iconMidX - 14, y: (bounds.height - 28) / 2, width: 28, height: 28)
        icon.frame = tile.frame.insetBy(dx: 5, dy: 5)
        remove.frame = NSRect(x: bounds.width - 32, y: (bounds.height - 24) / 2, width: 24, height: 24)
        var end = remove.isHidden ? bounds.width - 12 : remove.frame.minX - 4
        if let keyCap {
            let size = keyCap.intrinsicContentSize
            keyCap.frame = NSRect(x: end - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            end = keyCap.frame.minX - 8
        }
        let detailWidth = min(ceil(detail.intrinsicContentSize.width) + 4, bounds.width * 0.4)
        let height = title.intrinsicContentSize.height
        detail.frame = NSRect(x: end - detailWidth, y: (bounds.height - detail.intrinsicContentSize.height) / 2,
                              width: detailWidth, height: detail.intrinsicContentSize.height)
        title.frame = NSRect(x: Self.titleX, y: (bounds.height - height) / 2, width: detail.frame.minX - Self.titleX - 12, height: height)
    }

    override func updateLayer() {
        back.layer?.backgroundColor = fill?.color(in: self) ?? NSColor.clear.cgColor
        tile.layer?.backgroundColor = selected ? NSColor.white.withAlphaComponent(effectiveAppearance.isDark ? 0.12 : 1).cgColor : NSColor.clear.cgColor
    }
}

// The site a site search runs on, shown before the command bar's field.
@MainActor
final class SitePill: NSView {
    private let label = NSTextField(labelWithString: "")
    var title: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            invalidateIntrinsicContentSize()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .controlAccentColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 26),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7)
        NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
        shape.fill()
    }
}

// The selected row's actions with their keys, Raycast's Cmd+K panel.
@MainActor
final class ActionPanel: NSView {
    static let width: CGFloat = 280
    private static let headerHeight: CGFloat = 30
    private static let rowHeight: CGFloat = 32
    let box = CommandPanel()
    private let header = NSTextField(labelWithString: "")
    private(set) var rowViews: [ActionRowView] = []
    private(set) var selected = 0
    var onRun: ((CommandAction) -> Void)?
    var title: String { header.stringValue }
    var chosen: CommandAction? { rowViews.indices.contains(selected) ? rowViews[selected].action : nil }
    var fittingHeight: CGFloat { Self.headerHeight + CGFloat(rowViews.count) * Self.rowHeight + 6 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        header.font = .systemFont(ofSize: 12, weight: .medium)
        header.textColor = .secondaryLabelColor
        header.lineBreakMode = .byTruncatingTail
        box.addSubview(header)
        addSubview(box)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // A click between the rows stays in the panel instead of reaching the bar, which would close.
    override func mouseDown(with event: NSEvent) {}

    func show(_ actions: [CommandAction], title: String) {
        header.stringValue = title
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews = actions.map { action in
            let view = ActionRowView(action: action)
            view.onClick = { [weak self] in self?.onRun?(action) }
            box.addSubview(view)
            return view
        }
        selected = 0
        refresh()
        isHidden = false
        needsLayout = true
    }

    func move(by step: Int) {
        guard !rowViews.isEmpty else { return }
        selected = (selected + step + rowViews.count) % rowViews.count
        refresh()
    }

    private func refresh() {
        for (offset, view) in rowViews.enumerated() { view.selected = offset == selected }
    }

    override func layout() {
        super.layout()
        box.frame = bounds
        header.frame = NSRect(x: 14, y: (Self.headerHeight - header.intrinsicContentSize.height) / 2 + 2, width: bounds.width - 28,
                              height: header.intrinsicContentSize.height)
        for (offset, view) in rowViews.enumerated() {
            view.frame = NSRect(x: 6, y: Self.headerHeight + CGFloat(offset) * Self.rowHeight, width: bounds.width - 12, height: Self.rowHeight)
        }
    }
}

@MainActor
final class ActionRowView: HoverView, PanelTinted {
    let action: CommandAction
    private let title = NSTextField(labelWithString: "")
    let keys: KeyCaps
    var onClick: (() -> Void)?
    var selected = false { didSet { needsDisplay = true } }

    init(action: CommandAction) {
        self.action = action
        keys = KeyCaps(action.shortcut)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        title.stringValue = action.title
        title.textColor = action.blocked == nil ? .labelColor : .tertiaryLabelColor
        keys.dimmed = action.blocked != nil
        title.font = .systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        addSubview(title)
        addSubview(keys)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func layout() {
        super.layout()
        let size = keys.intrinsicContentSize
        keys.frame = NSRect(x: bounds.width - size.width - 8, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        let height = title.intrinsicContentSize.height
        title.frame = NSRect(x: 10, y: (bounds.height - height) / 2, width: keys.frame.minX - 18, height: height)
    }

    var fill: RowFill? { selected ? .selected : hovered ? .hover : nil }

    override func updateLayer() {
        layer?.backgroundColor = fill?.color(in: self) ?? NSColor.clear.cgColor
    }
}

// A shortcut as one key cap per symbol, the way Raycast draws them.
@MainActor
final class KeyCaps: NSView {
    private static let font = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let size: CGFloat = 20
    private static let gap: CGFloat = 3
    private let symbols: [String]
    var dimmed = false { didSet { needsDisplay = true } }

    convenience init(_ shortcut: String) { self.init(caps: shortcut.map(String.init)) }

    // The Escape symbol reads as a refresh arrow at this size, so a cap can hold a word such as esc.
    init(caps: [String]) {
        symbols = caps
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private func width(of symbol: String) -> CGFloat {
        max(Self.size, ceil((symbol as NSString).size(withAttributes: [.font: Self.font]).width) + 10)
    }

    override var intrinsicContentSize: NSSize {
        let widths = symbols.map(width(of:))
        return NSSize(width: widths.reduce(0, +) + CGFloat(max(0, symbols.count - 1)) * Self.gap, height: Self.size)
    }

    // A capture renders views with draw(_:), so the caps paint themselves instead of using layers.
    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        let color: NSColor = dimmed ? .tertiaryLabelColor : .secondaryLabelColor
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: color]
        for symbol in symbols {
            let width = width(of: symbol)
            let cap = NSRect(x: x, y: 0, width: width, height: Self.size)
            NSColor.labelColor.withAlphaComponent(dimmed ? 0.04 : 0.08).setFill()
            NSBezierPath(roundedRect: cap, xRadius: 5, yRadius: 5).fill()
            let text = (symbol as NSString).size(withAttributes: attributes)
            (symbol as NSString).draw(at: NSPoint(x: cap.midX - text.width / 2, y: cap.midY - text.height / 2), withAttributes: attributes)
            x += width + Self.gap
        }
    }
}

// Raycast's bottom bar: the selected row's main action with Return, then the Cmd+K panel.
@MainActor
final class CommandFooter: NSView {
    let primary = FooterButton(shortcut: CommandAction.Kind.choose.shortcut)
    let actions = FooterButton(shortcut: "⌘K")

    override init(frame: NSRect) {
        super.init(frame: frame)
        actions.title = "Actions"
        addSubview(primary)
        addSubview(actions)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        needsLayout = true
    }

    // The window's first layout reaches the hidden bar too, so the key caps are measured only once the footer shows.
    override func layout() {
        super.layout()
        guard !isHiddenOrHasHiddenAncestor else { return }
        let actionsWidth = actions.fittingWidth
        actions.frame = NSRect(x: bounds.width - actionsWidth - CommandBar.inset, y: 6, width: actionsWidth, height: bounds.height - 12)
        let primaryWidth = primary.fittingWidth
        primary.frame = NSRect(x: actions.frame.minX - 17 - primaryWidth, y: 6, width: primaryWidth, height: bounds.height - 12)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        if !primary.isHidden {
            NSRect(x: actions.frame.minX - 9, y: 12, width: 1, height: bounds.height - 24).fill()
        }
    }
}

@MainActor
final class FooterButton: HoverView {
    private let label = NSTextField(labelWithString: "")
    private let keys: KeyCaps
    var onClick: (() -> Void)?
    var title: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            superview?.needsLayout = true
        }
    }
    private var labelWidth: CGFloat { ceil(label.intrinsicContentSize.width) + 2 }
    var fittingWidth: CGFloat { 6 + labelWidth + 6 + keys.intrinsicContentSize.width + 6 }

    init(shortcut: String) {
        keys = KeyCaps(shortcut)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabelColor
        addSubview(label)
        addSubview(keys)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func updateLayer() {
        layer?.backgroundColor = hovered ? RowFill.hover.color(in: self) : NSColor.clear.cgColor
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard !isHiddenOrHasHiddenAncestor else { return }
        let height = label.intrinsicContentSize.height
        label.frame = NSRect(x: 6, y: (bounds.height - height) / 2, width: labelWidth, height: height)
        let size = keys.intrinsicContentSize
        keys.frame = NSRect(x: label.frame.maxX + 6, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }
}
