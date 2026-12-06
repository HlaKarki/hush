import AppKit

// Where a chat's tab stands when the panel can't just attach the chat to the shown page.
enum OriginNote: Equatable {
    case closed(replyTo: String?, reopen: Bool)
    case elsewhere(space: String)

    var kind: String {
        switch self {
        case .closed: "closed"
        case .elsewhere: "elsewhere"
        }
    }

    var text: String {
        switch self {
        case let .closed(replyTo, _):
            replyTo.map { "This chat's tab is closed, so your reply goes to \($0)." } ?? "This chat's tab is closed."
        case let .elsewhere(space):
            "This chat's tab is in \(space)."
        }
    }

    var button: String? {
        switch self {
        case let .closed(_, reopen): reopen ? "Reopen" : nil
        case .elsewhere: "Show Tab"
        }
    }
}

// One muted line above the composer, with the one action that puts the chat back on its own tab.
@MainActor
final class OriginNoteView: NSView {
    static let inset: CGFloat = 10
    private static let pad: CGFloat = 14
    private static let gap: CGFloat = 8
    private static let rest: CGFloat = 6

    let label = NSTextField(wrappingLabelWithString: "")
    let button = DialogButton(title: "Reopen", role: .plain, compact: true)
    private(set) var shown: OriginNote?
    var onButton: (() -> Void)?

    init() {
        super.init(frame: .zero)
        isHidden = true
        label.font = AnswerCard.metaFont
        label.textColor = .secondaryLabelColor
        label.isSelectable = false
        button.onClick = { [weak self] in self?.onButton?() }
        addSubview(label)
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(_ note: OriginNote?) {
        guard note != shown else { return }
        shown = note
        isHidden = note == nil
        guard let note else { return }
        label.stringValue = note.text
        label.toolTip = note.text
        button.isHidden = note.button == nil
        if let title = note.button { button.title = title }
        needsLayout = true
    }

    private func labelWidth(for width: CGFloat) -> CGFloat {
        let room = width - 2 * Self.pad
        return max(0, button.isHidden ? room : room - Self.gap - button.intrinsicContentSize.width)
    }

    // The cell draws only the lines that fully fit its frame, and boundingRect reads a hair short of that, so the cell sizes itself.
    private func textHeight(for width: CGFloat) -> CGFloat {
        guard shown != nil, let cell = label.cell else { return 0 }
        let bounds = NSRect(x: 0, y: 0, width: labelWidth(for: width) + 4, height: 10_000)
        return ceil(cell.cellSize(forBounds: bounds).height)
    }

    func height(for width: CGFloat) -> CGFloat {
        guard shown != nil else { return 0 }
        return max(textHeight(for: width), button.isHidden ? 0 : button.intrinsicContentSize.height) + 2 * Self.rest
    }

    override func layout() {
        super.layout()
        let room = labelWidth(for: bounds.width)
        let text = textHeight(for: bounds.width)
        // The cell draws its text 2 pt in, so the label starts 2 pt early to line the words up with the composer's.
        label.frame = NSRect(x: Self.pad - 2, y: (bounds.height - text) / 2, width: room + 4, height: text)
        let size = button.intrinsicContentSize
        button.frame = NSRect(x: bounds.width - Self.pad - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }
}
