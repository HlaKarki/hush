import AppKit

// An NSAlert sheet takes the keyboard and clicks from the whole window, so every window draws a page's dialogs over
// the page the way Chrome does, and the sidebar, Ctrl+Tab and the command bar keep working.
@MainActor
final class CardDialog: NSObject, PageDialogPresenter, NSTextFieldDelegate {
    struct Showing {
        let dialog: PageDialog
        let page: HushPage
        let fields: [NSTextField]
        let reply: (PageDialogAnswer) -> Void
    }

    let view = CardDialogView()
    private weak var window: NSWindow?
    private var waiting: [(dialog: PageDialog, page: HushPage, reply: (PageDialogAnswer) -> Void)] = []
    // Claude's page covers the tab, so its dialog waits hidden and comes back when the user returns.
    private var covered = false
    private(set) var showing: Showing?
    // Answering takes the focused view out of the window, so the page takes the keyboard back.
    var onAnswered: (() -> Void)?
    // Hush's own ask covers the card, so a page dialog that arrives under it waits for the keyboard.
    var keyboardTaken: (() -> Bool)?

    init(window: NSWindow) {
        self.window = window
        super.init()
        view.onAnswer = { [weak self] accept in self?.answer(accept: accept) }
        view.onClick = { [weak self] in self?.focus() }
    }

    func present(_ dialog: PageDialog, from page: HushPage, reply: @escaping (PageDialogAnswer) -> Void) {
        waiting.append((dialog, page, reply))
        showNext()
    }

    func dismissDialog(from page: HushPage) { drop(page) }

    func withdraw(from page: HushPage) {
        if let showing, showing.page === page, showing.dialog.kind == .prompt { page.promptDraft = showing.fields.first?.stringValue }
        drop(page)
    }

    // Puts the keyboard back in the dialog, and says whether one shows.
    @discardableResult
    func focus() -> Bool {
        guard !covered, let showing, let window else { return false }
        if keyboardTaken?() == true { return true }
        if let field = showing.fields.first {
            guard !showing.fields.contains(where: { $0.currentEditor() != nil }) else { return true }
            window.makeFirstResponder(field)
            field.selectText(nil)
        } else {
            window.makeFirstResponder(view.panel)
        }
        return true
    }

    func setCovered(_ on: Bool) {
        covered = on
        view.isHidden = on || showing == nil
        if !on, showing != nil { focus() }
    }

    private func drop(_ page: HushPage) {
        waiting.removeAll { $0.page === page }
        guard showing?.page === page else { return }
        showing = nil
        view.clear()
        showNext()
    }

    private func showNext() {
        guard showing == nil, !waiting.isEmpty else { return }
        let (dialog, page, reply) = waiting.removeFirst()
        let leave = dialog.defaultText.flatMap { $0.isEmpty ? nil : $0 } ?? "Leave"
        let titles: [String] = switch dialog.kind {
        case .alert: ["OK"]
        case .confirm, .prompt: ["OK", "Cancel"]
        case .beforeUnload: [leave, "Stay"]
        case .signIn: ["Sign In", "Cancel"]
        }
        let fields = Self.fields(for: dialog, draft: page.promptDraft)
        for field in fields { field.delegate = self }
        showing = Showing(dialog: dialog, page: page, fields: fields, reply: reply)
        view.show(title: dialog.kind == .beforeUnload ? "Leave this page?" : dialog.title,
                  message: dialog.kind == .beforeUnload ? "Changes you made may not be saved." : dialog.message,
                  fields: fields, buttons: titles)
        view.isHidden = covered
        if !covered { focus() }
    }

    private func answer(accept: Bool) {
        guard let shown = showing else { return }
        let value: PageDialogAnswer = switch (accept, shown.dialog.kind) {
        case (false, _): .cancel
        case (true, .signIn): .signIn(user: shown.fields[0].stringValue, password: shown.fields[1].stringValue)
        case (true, _): .accept(text: shown.fields.first?.stringValue)
        }
        let hadFocus = window.map { holdsFocus($0.firstResponder) } ?? false
        showing = nil
        view.clear()
        shown.reply(value)
        showNext()
        if showing == nil, hadFocus { onAnswered?() }
    }

    private func holdsFocus(_ responder: NSResponder?) -> Bool {
        guard let window else { return false }
        return responder === window || (responder as? NSView)?.isDescendant(of: view) == true
    }

    // MARK: NSTextFieldDelegate

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let fields = showing?.fields, let index = fields.firstIndex(where: { $0 === control }) else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            answer(accept: true)
        case #selector(NSResponder.cancelOperation(_:)):
            answer(accept: false)
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            let step = selector == #selector(NSResponder.insertTab(_:)) ? 1 : -1
            let next = fields[(index + step + fields.count) % fields.count]
            window?.makeFirstResponder(next)
            next.selectText(nil)
        default:
            return false
        }
        return true
    }

    private static func fields(for dialog: PageDialog, draft: String?) -> [NSTextField] {
        switch dialog.kind {
        case .prompt:
            return [LineField(string: draft ?? dialog.defaultText ?? "")]
        case .signIn:
            let user = LineField(string: "")
            user.placeholderString = "Username"
            let password = NSSecureTextField(string: "")
            password.placeholderString = "Password"
            return [user, password]
        default:
            return []
        }
    }
}

// Dims the page and holds the dialog's panel at its top, the way Chrome places a tab's dialog, and keeps clicks and
// scrolls off the page below.
@MainActor
final class CardDialogView: NSView {
    static let width: CGFloat = 380
    let panel = DialogPanel()
    private let panelWidth: NSLayoutConstraint
    var buttons: [DialogButton] { panel.buttons }
    var onAnswer: ((Bool) -> Void)?
    var onClick: (() -> Void)?
    var onShown: (() -> Void)?
    var shownPanel: NSView? { isHidden ? nil : panel }

    override init(frame: NSRect) {
        panelWidth = panel.widthAnchor.constraint(equalToConstant: Self.width)
        super.init(frame: frame)
        isHidden = true
        wantsLayer = true
        panel.wrapWidth = Self.width
        panel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panel)
        panel.onAction = { [weak self] index in self?.onAnswer?(index == 0) }
        panel.onReturn = { [weak self] in self?.onAnswer?(true) }
        panel.onCancel = { [weak self] in self?.onAnswer?(false) }
        panel.onClick = { [weak self] in self?.onClick?() }
        NSLayoutConstraint.activate([
            panelWidth,
            panel.centerXAnchor.constraint(equalTo: centerXAnchor),
            panel.topAnchor.constraint(equalTo: topAnchor, constant: 24),
            panel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -24),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // A pop-up can be narrower than the dialog, so the panel leaves 16 pt of the page on each side.
    override func layout() {
        let width = max(200, min(Self.width, bounds.width - 32))
        if panelWidth.constant != width {
            panelWidth.constant = width
            panel.wrapWidth = width
        }
        super.layout()
    }

    // The first title answers yes and sits rightmost, as macOS orders a dialog's buttons.
    func show(title: String, message: String, fields: [NSTextField], buttons titles: [String]) {
        let actions = titles.enumerated().map { index, name in
            DialogPanel.Action(title: name, keys: index == 0 ? ["↩"] : ["esc"], role: index == 0 ? .primary : .plain)
        }
        panel.show(title: title, message: message, fields: fields, actions: actions)
        let entering = isHidden
        isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        if entering { Motion.enter(self, name: "dialog", scale: 0.97, duration: 0.2, grow: panel) }
        onShown?()
    }

    func clear() {
        isHidden = true
        panel.clear()
    }

    // A drawn dim fills a backing store as big as the window, about 195 ms a show, so the layer's own color dims.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.black.withAlphaComponent(0.25).cgColor }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}
