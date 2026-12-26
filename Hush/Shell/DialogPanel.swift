import AppKit
import HushCore

// One question from Hush itself, such as a Space's new name. Every ask has its main action, and Cancel unless it only tells the user something.
struct Ask {
    struct Field {
        var text = ""
        var placeholder: String?
        // A list ends with a comma, so the caret goes after it and typing adds to the list.
        var caretAtEnd = false
    }

    let title: String
    let message: String
    var field: Field?
    let confirm: String
    // Nothing brings the thing back, so Return cancels and the action takes a click or Cmd+Delete.
    var destructive = false
    var icon: NSImage?
    var cancel = true
    // Hush's Space icons show above the field, and the tint colors the tile under the pointer and the ring on the Space's own icon.
    var icons: Icons?
    // More choices, under the field.
    var form: NSView?
    // The form can leave the main action nothing to do, so the action dims and takes no key until this says yes.
    var ready: (() -> Bool)?
    // What the ask is about can end by itself, and the ask goes away with it.
    var stands: (() -> Bool)?

    struct Icons {
        let tint: NSColor
        let picked: String?
    }
}

// Hush's dialog, drawn like the command bar: its panel, then the actions in a footer beside their key caps.
@MainActor
final class DialogPanel: NSView {
    enum Role: String { case primary, plain, destructive }

    struct Action {
        let title: String
        // One cap each, so a cap can hold a word.
        let keys: [String]
        let role: Role
    }

    static let width: CGFloat = 420
    private static let footerHeight: CGFloat = 44
    // The owner sets the panel's width, and the message wraps to it.
    var wrapWidth: CGFloat = DialogPanel.width {
        didSet { message.preferredMaxLayoutWidth = wrapWidth - 40 }
    }
    private static let iconSize: CGFloat = 64
    // An app icon keeps a clear margin inside its image, so the image overhangs its box by that much and the icon's shape lines up with the text.
    private static let iconMargin: CGFloat = 6
    let iconBox = NSView()
    private let icon = NSImageView()
    let title = NSTextField(labelWithString: "")
    let message = NSTextField(wrappingLabelWithString: "")
    private let accessoryBox = NSStackView()
    private let fieldStack = NSStackView()
    private let stack = NSStackView()
    private let footer = DialogFooter()
    var buttons: [DialogButton] { footer.buttons }
    var onAction: ((Int) -> Void)?
    var onCancel: (() -> Void)?
    // Return answers a dialog with no field, and what it answers is the owner's call.
    var onReturn: (() -> Void)?
    var onClick: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 24
        layer?.shadowOffset = NSSize(width: 0, height: -8)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        message.font = .systemFont(ofSize: 13)
        message.textColor = .secondaryLabelColor
        message.maximumNumberOfLines = 16
        message.preferredMaxLayoutWidth = wrapWidth - 40
        fieldStack.orientation = .vertical
        fieldStack.spacing = 8
        accessoryBox.orientation = .vertical
        accessoryBox.isHidden = true
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.frame = NSRect(x: 0, y: 0, width: Self.iconSize, height: Self.iconSize).insetBy(dx: -Self.iconMargin, dy: -Self.iconMargin)
        iconBox.addSubview(icon)
        iconBox.isHidden = true
        for view in [iconBox, title, message, accessoryBox, fieldStack] { stack.addArrangedSubview(view) }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(12, after: iconBox)
        stack.setCustomSpacing(14, after: message)
        stack.setCustomSpacing(12, after: accessoryBox)
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 16, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        footer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        addSubview(footer)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            iconBox.widthAnchor.constraint(equalToConstant: Self.iconSize),
            iconBox.heightAnchor.constraint(equalToConstant: Self.iconSize),
            fieldStack.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            accessoryBox.widthAnchor.constraint(equalTo: fieldStack.widthAnchor),
            title.widthAnchor.constraint(lessThanOrEqualTo: fieldStack.widthAnchor),
            footer.topAnchor.constraint(equalTo: stack.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: Self.footerHeight),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // The first action is the main one and sits rightmost, as macOS orders a dialog's buttons.
    // An accessory below the fields holds choices that follow from the typed text, and one above them helps fill it in.
    func show(icon image: NSImage? = nil, title text: String, message body: String, accessory: NSView? = nil, below: Bool = false,
              fields: [NSTextField], actions: [Action]) {
        icon.image = image
        iconBox.isHidden = image == nil
        title.stringValue = text
        title.toolTip = text
        message.stringValue = body
        message.isHidden = body.isEmpty
        accessoryBox.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let accessory {
            accessoryBox.addArrangedSubview(accessory)
            accessory.widthAnchor.constraint(equalTo: accessoryBox.widthAnchor).isActive = true
        }
        accessoryBox.isHidden = accessory == nil
        stack.removeArrangedSubview(accessoryBox)
        stack.insertArrangedSubview(accessoryBox, at: (stack.arrangedSubviews.firstIndex(of: below ? fieldStack : message) ?? 0) + 1)
        stack.setCustomSpacing(below ? 16 : NSStackView.useDefaultSpacing, after: fieldStack)
        fieldStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for field in fields {
            let box = FieldBox(field)
            fieldStack.addArrangedSubview(box)
            box.widthAnchor.constraint(equalTo: fieldStack.widthAnchor).isActive = true
        }
        fieldStack.isHidden = fields.isEmpty
        footer.show(actions) { [weak self] index in self?.onAction?(index) }
        needsLayout = true
    }

    func clear() {
        accessoryBox.arrangedSubviews.forEach { $0.removeFromSuperview() }
        accessoryBox.isHidden = true
        fieldStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        footer.show([]) { _ in }
    }

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // A click on the panel's own ground would take the keyboard from the field, so the owner puts it back.
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func insertNewline(_ sender: Any?) { onReturn?() }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    // A key the dialog has no use for would beep, so it goes nowhere.
    override func doCommand(by selector: Selector) {
        if responds(to: selector) { perform(selector, with: nil) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 12, yRadius: 12)
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        NSColor.labelColor.withAlphaComponent(0.12).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()
    }
}

// A text field with no system bezel or focus ring, on a soft fill like the address field's.
@MainActor
final class FieldBox: NSView {
    private static let height: CGFloat = 34
    let field: NSTextField

    init(_ field: NSTextField) {
        self.field = field
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 14)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }

    override func layout() {
        super.layout()
        let height = field.intrinsicContentSize.height
        field.frame = NSRect(x: 10, y: (bounds.height - height) / 2, width: bounds.width - 20, height: height)
    }

    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        shape.fill()
        NSColor.labelColor.withAlphaComponent(0.1).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
}

@MainActor
final class DialogFooter: NSView {
    private(set) var buttons: [DialogButton] = []

    func show(_ actions: [DialogPanel.Action], run: @escaping (Int) -> Void) {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = actions.enumerated().map { index, action in
            let button = DialogButton(action)
            button.onClick = { run(index) }
            addSubview(button)
            return button
        }
        needsLayout = true
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        var end = bounds.width - 10
        for button in buttons {
            let width = button.fittingWidth
            button.frame = NSRect(x: end - width, y: 8, width: width, height: bounds.height - 16)
            end = button.frame.minX - 6
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}

// The command bar's footer button with a role: the main action keeps a fill, and one that destroys something reads red.
// A prompt over the page uses it with no key caps, since no key answers there.
@MainActor
class DialogButton: HoverView {
    private(set) var action: DialogPanel.Action
    private let label = NSTextField(labelWithString: "")
    // A second label after the title, for a pick that reads with a qualifier such as the model's effort.
    private let note = NSTextField(labelWithString: "")
    private let lead = NSImageView()
    private let trail = NSImageView()
    private let keys: KeyCaps
    private let compact: Bool
    // The toast is a pill, so its button takes a rounder corner to sit inside it.
    var cornerRadius: CGFloat = 7 { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?
    // A button with nothing to do stays in its place, dim, so the bar around it doesn't move.
    var isEnabled = true { didSet { if isEnabled != oldValue { relabel(action) } } }
    // The one button the user must press now takes its bar's status color.
    var tint: NSColor? { didSet { relabel(action) } }
    // A button that carries the weight of a filled control, like an ask's Done, draws its fill in this color with dark text.
    var solid: NSColor? { didSet { relabel(action) } }
    // A picker that reads as a label takes no fill at rest, so only the pointer lights it.
    var bare = false { didSet { needsDisplay = true } }
    // An SF Symbol before the title, in the title's color.
    var symbol: String? { didSet { relabel(action) } }
    var detail: String? { didSet { relabel(action) } }
    fileprivate var trailing: String? { didSet { relabel(action) } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private static let leadSize: CGFloat = 14
    private static let trailSize: CGFloat = 9
    private var labelWidth: CGFloat { action.title.isEmpty ? 0 : ceil(label.intrinsicContentSize.width) + 2 }
    private var noteWidth: CGFloat { detail == nil ? 0 : ceil(note.intrinsicContentSize.width) + 2 }
    private var contentWidth: CGFloat {
        let parts = [lead.isHidden ? 0 : Self.leadSize, labelWidth, noteWidth, trail.isHidden ? 0 : Self.trailSize].filter { $0 > 0 }
        return parts.reduce(0, +) + CGFloat(max(0, parts.count - 1)) * 4
    }
    var fittingWidth: CGFloat {
        action.keys.isEmpty ? contentWidth + (compact ? 20 : 24) : 10 + contentWidth + 8 + keys.intrinsicContentSize.width + 6
    }

    var title: String {
        get { action.title }
        set { relabel(DialogPanel.Action(title: newValue, keys: action.keys, role: action.role)) }
    }

    var role: DialogPanel.Role {
        get { action.role }
        set { relabel(DialogPanel.Action(title: action.title, keys: action.keys, role: newValue)) }
    }

    init(_ action: DialogPanel.Action, compact: Bool = false) {
        self.action = action
        self.compact = compact
        keys = KeyCaps(caps: action.keys)
        super.init(frame: .zero)
        for view in [lead, label, note, trail, keys] as [NSView] { addSubview(view) }
        note.isHidden = true
        keys.isHidden = action.keys.isEmpty
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        relabel(action)
    }

    convenience init(title: String, role: DialogPanel.Role, compact: Bool = false) {
        self.init(DialogPanel.Action(title: title, keys: [], role: role), compact: compact)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func relabel(_ new: DialogPanel.Action) {
        action = new
        label.stringValue = new.title
        label.font = .systemFont(ofSize: compact ? 12 : 13, weight: tint == nil ? .medium : .semibold)
        label.textColor = if !isEnabled { .tertiaryLabelColor } else if solid != nil { .black } else if let tint { tint } else {
            switch new.role {
            case .primary: .labelColor
            case .plain: .secondaryLabelColor
            case .destructive: .systemRed
            }
        }
        show(symbol, in: lead, size: 12, weight: .medium)
        show(trailing, in: trail, size: 8, weight: .semibold)
        note.stringValue = detail ?? ""
        note.font = .systemFont(ofSize: compact ? 12 : 13, weight: .regular)
        note.textColor = .secondaryLabelColor
        note.isHidden = detail == nil
        if !new.title.isEmpty { setAccessibilityLabel(new.title) }
        setAccessibilityEnabled(isEnabled)
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    private func show(_ name: String?, in view: NSImageView, size: CGFloat, weight: NSFont.Weight) {
        view.isHidden = name == nil
        view.image = name.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        view.symbolConfiguration = .init(pointSize: size, weight: weight)
        view.contentTintColor = label.textColor
    }

    override var intrinsicContentSize: NSSize { NSSize(width: fittingWidth, height: compact ? 24 : 28) }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func viewDidHide() {
        super.viewDidHide()
        pressed = false
    }

    override func mouseDown(with event: NSEvent) { pressed = isEnabled }
    override func mouseDragged(with event: NSEvent) { pressed = isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) }

    // The action runs on the way up and only under the pointer, so dragging off the button backs out.
    override func mouseUp(with event: NSEvent) {
        pressed = false
        if isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onClick?()
        return true
    }

    override func layout() {
        super.layout()
        let height = label.intrinsicContentSize.height
        var x: CGFloat = action.keys.isEmpty ? (bounds.width - contentWidth) / 2 : 10
        let parts: [(NSView, CGFloat, CGFloat)] = [(lead, Self.leadSize, Self.leadSize), (label, labelWidth, height),
                                                   (note, noteWidth, height), (trail, Self.trailSize, Self.trailSize)]
        for (view, width, tall) in parts where !view.isHidden && width > 0 {
            view.frame = NSRect(x: x, y: (bounds.height - tall) / 2, width: width, height: tall)
            x += width + 4
        }
        let size = keys.intrinsicContentSize
        keys.frame = NSRect(x: x + 4, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        if let solid {
            let alpha = pressed ? 0.82 : hovered ? 0.92 : 1
            solid.withAlphaComponent(isEnabled ? alpha : 0.4).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return
        }
        let rest: CGFloat = bare ? 0 : action.role == .primary ? 0.08 : 0
        let alpha = rest + (pressed ? 0.14 : hovered ? 0.08 : 0)
        guard alpha > 0, isEnabled else { return }
        NSColor.labelColor.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
    }
}

// A pop-up button draws a macOS bezel, so this opens the same menu from Hush's button.
@MainActor
final class MenuButton: DialogButton {
    let items = NSMenu()
    // A menu a row builds on each press, so its items always read the row's state at that moment.
    var itemsProvider: (() -> NSMenu?)?

    init(title: String = "", chevron: Bool = true) {
        super.init(DialogPanel.Action(title: title, keys: [], role: .primary), compact: true)
        trailing = chevron ? "chevron.down" : nil
        setAccessibilityRole(.popUpButton)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // The debug menu verb asks the view for its menu, so a test picks an item with no menu on screen.
    override func menu(for event: NSEvent) -> NSMenu? { isEnabled ? itemsProvider?() ?? items : nil }

    override func mouseDown(with event: NSEvent) { open() }
    override func mouseUp(with event: NSEvent) {}

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        open()
        return true
    }

    private func open() {
        guard isEnabled else { return }
        (itemsProvider?() ?? items).popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
        // The menu takes the pointer's events while it is open, so the hover is read again once it closes.
        if let window { pointer(window.mouseLocationOutsideOfEventStream) }
    }
}

// Dims the whole window and holds the dialog over it, so a click anywhere outside the dialog cancels, like the command bar.
@MainActor
final class AskLayer: NSView {
    let panel = DialogPanel()
    var onOutsideClick: (() -> Void)?
    // A capture draws the window first and the ask again on top, so the first pass leaves the dim out.
    var paintsDim = true { didSet { updateLayer() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        wantsLayer = true
        panel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panel)
        let width = panel.widthAnchor.constraint(equalToConstant: DialogPanel.width)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            width,
            panel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
            panel.centerXAnchor.constraint(equalTo: centerXAnchor),
            // A little above the middle, where the eye rests on a window.
            NSLayoutConstraint(item: panel, attribute: .centerY, relatedBy: .equal, toItem: self, attribute: .centerY, multiplier: 0.8, constant: 0),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // A drawn dim fills a backing store as big as the window, about 195 ms a show, so the layer's own color dims.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = paintsDim ? NSColor.black.withAlphaComponent(0.25).cgColor : nil }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onOutsideClick?() }
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}

// Shows Hush's own asks one at a time in the main window instead of a system alert sheet.
@MainActor
final class AppAsk: NSObject, NSTextFieldDelegate {
    struct Showing {
        let ask: Ask
        let field: NSTextField?
        let icons: SpaceIconGrid?
        let reply: (String?) -> Void
    }

    let view = AskLayer()
    private weak var window: NSWindow?
    private(set) var showing: Showing?
    // Answering takes the focused view out of the window, so the page takes the keyboard back.
    var onAnswered: (() -> Void)?

    init(window: NSWindow) {
        self.window = window
        super.init()
        view.onOutsideClick = { [weak self] in self?.answer(confirm: false) }
        view.panel.onAction = { [weak self] index in self?.answer(confirm: index == 0) }
        view.panel.onCancel = { [weak self] in self?.answer(confirm: false) }
        view.panel.onReturn = { [weak self] in self?.pressReturn() }
        view.panel.onClick = { [weak self] in self?.focus() }
    }

    // The reply gets the field's text on the main action, an empty string when the ask has no field, and nil on Cancel.
    @discardableResult
    func show(_ ask: Ask, reply: @escaping (String?) -> Void) -> Bool {
        guard showing == nil else { return false }
        let field = ask.field.map { spec in
            let field = LineField(string: spec.text)
            field.placeholderString = spec.placeholder
            field.delegate = self
            return field
        }
        let icons = ask.icons.map { SpaceIconGrid(tint: $0.tint, picked: $0.picked) }
        icons?.onPick = { [weak self] id in self?.answer(confirm: true, picked: id) }
        showing = Showing(ask: ask, field: field, icons: icons, reply: reply)
        let main = DialogPanel.Action(title: ask.confirm, keys: ask.destructive ? ["⌘", "⌫"] : ["↩"], role: ask.destructive ? .destructive : .primary)
        let cancel = DialogPanel.Action(title: "Cancel", keys: ask.destructive ? ["↩"] : ["esc"], role: ask.destructive ? .primary : .plain)
        view.panel.show(icon: ask.icon, title: ask.title, message: ask.message, accessory: icons ?? ask.form, below: icons == nil,
                        fields: field.map { [$0] } ?? [], actions: ask.cancel ? [main, cancel] : [main])
        refresh()
        view.isHidden = false
        view.layoutSubtreeIfNeeded()
        Motion.enter(view, name: "ask", scale: 0.97, duration: 0.2, grow: view.panel)
        focus()
        if let field, let editor = field.currentEditor() {
            let length = (field.stringValue as NSString).length
            editor.selectedRange = ask.field?.caretAtEnd == true ? NSRange(location: length, length: 0) : NSRange(location: 0, length: length)
        }
        return true
    }

    // A form's change calls this, so the main action dims the moment it has nothing to do.
    func refresh() {
        guard let showing else { return }
        view.panel.buttons.first?.isEnabled = showing.ask.ready?() ?? true
    }

    func recheck() {
        if showing?.ask.stands?() == false { answer(confirm: false) }
    }

    // Puts the keyboard back in the dialog, and says whether one shows.
    @discardableResult
    func focus() -> Bool {
        guard let showing, let window else { return false }
        if let field = showing.field {
            if field.currentEditor() == nil { window.makeFirstResponder(field) }
        } else {
            window.makeFirstResponder(view.panel)
        }
        return true
    }

    var holdsKeyboard: Bool {
        guard let showing, let window else { return false }
        return showing.field.map { $0.currentEditor() != nil } ?? (window.firstResponder === view.panel)
    }

    func escape() -> Bool {
        guard showing != nil else { return false }
        answer(confirm: false)
        return true
    }

    // Cmd+Delete is the only key that runs an action nothing brings back.
    func keyEquivalent(_ event: NSEvent) -> Bool {
        guard let showing, showing.ask.destructive, event.type == .keyDown, event.keyCode == 51,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else { return false }
        answer(confirm: true)
        return true
    }

    private func pressReturn() {
        guard let showing else { return }
        answer(confirm: !showing.ask.destructive, picked: showing.icons?.highlighted.map { SpaceIcon.glyphs[$0].id })
    }

    // The arrows belong to the field's text until Down takes them into the icons, so a move the grid has no use for says false.
    private func moveIcon(_ dx: Int, _ dy: Int) -> Bool {
        guard let icons = showing?.icons, icons.highlighted != nil || dy > 0 else { return false }
        icons.highlighted = SpaceIcon.step(from: icons.highlighted, dx: dx, dy: dy, picked: icons.picked)
        return true
    }

    func controlTextDidChange(_ note: Notification) {
        showing?.icons?.highlighted = nil
    }

    // A clicked or highlighted icon answers with its name in place of the field's text.
    private func answer(confirm: Bool, picked: String? = nil) {
        guard let shown = showing else { return }
        if confirm, shown.ask.ready?() == false { return }
        let text = picked ?? shown.field?.stringValue ?? ""
        showing = nil
        window?.makeFirstResponder(nil)
        view.isHidden = true
        view.panel.clear()
        shown.reply(confirm ? text : nil)
        // The reply may ask again, as a wrong name could, so the page gets the keyboard only when nothing shows.
        if showing == nil { onAnswered?() }
    }

    // MARK: NSTextFieldDelegate

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): pressReturn()
        case #selector(NSResponder.cancelOperation(_:)): answer(confirm: false)
        case #selector(NSResponder.moveDown(_:)): return moveIcon(0, 1)
        case #selector(NSResponder.moveUp(_:)): return moveIcon(0, -1)
        case #selector(NSResponder.moveLeft(_:)): return moveIcon(-1, 0)
        case #selector(NSResponder.moveRight(_:)): return moveIcon(1, 0)
        // The dialog holds one field, so Tab has nowhere to go and stays out of the views behind it.
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): break
        default: return false
        }
        return true
    }
}
