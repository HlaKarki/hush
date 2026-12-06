import AppKit

// Arc's find bar: a small panel at the top right of the page card with the field, the count and the step buttons.
@MainActor
final class FindBar: RaisedCard, NSTextFieldDelegate {
    let field = LineField(string: "")
    let count = NSTextField(labelWithString: "")
    private(set) var previous: FirstClickButton!
    private(set) var next: FirstClickButton!
    private(set) var close: FirstClickButton!
    private(set) var matches = 0
    private(set) var active = 0
    // Whether the page's marks show the last answer, since a count can come back without them.
    private(set) var marked = false
    var onSearch: ((_ text: String, _ forward: Bool) -> Void)?
    var onClose: (() -> Void)?

    init() {
        super.init(radius: 10)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 14)
        field.placeholderString = "Find on page"
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        previous = button("chevron.up", "Previous match", #selector(previousMatch))
        previous.toolTip = MenuCommands.tip("Previous match", #selector(AppController.findPrevious(_:)))
        next = button("chevron.down", "Next match", #selector(nextMatch))
        next.toolTip = MenuCommands.tip("Next match", #selector(AppController.findNext(_:)))
        close = button("xmark", "Close", #selector(closeBar))
        previous.isEnabled = false
        next.isEnabled = false
        let stack = NSStackView(views: [field, count, previous, next, close])
        stack.spacing = 4
        stack.setCustomSpacing(10, after: count)
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func button(_ symbol: String, _ label: String, _ action: Selector) -> FirstClickButton {
        let button = FirstClickButton.icon(symbol, label, bezel: .accessoryBarAction, target: self, action: action)
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    func show(matches: Int, active: Int, marked: Bool) {
        self.matches = matches
        self.active = active
        self.marked = marked
        // The engine's first answers can name no active match yet, so the count starts at 1.
        count.stringValue = field.stringValue.isEmpty ? "" : matches == 0 ? "No matches" : "\(max(active, 1)) of \(matches)"
        previous.isEnabled = matches > 0
        next.isEnabled = matches > 0
    }

    func clear() {
        matches = 0
        active = 0
        marked = false
        count.stringValue = ""
        previous.isEnabled = false
        next.isEnabled = false
    }

    @objc private func previousMatch() { onSearch?(field.stringValue, false) }
    @objc private func nextMatch() { onSearch?(field.stringValue, true) }
    @objc private func closeBar() { onClose?() }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ note: Notification) {
        onSearch?(field.stringValue, true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            onSearch?(field.stringValue, !((window as? HushWindow)?.keyDownFlags.contains(.shift) ?? false))
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
        default:
            return false
        }
        return true
    }
}
