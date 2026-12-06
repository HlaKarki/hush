import AppKit

// Claude's ask, docked at the bottom of the chat that asked, so the answer is one click from where the user reads the job.
@MainActor
final class ChatAsk: NSView {
    static let inset: CGFloat = 10
    private static let pad: CGFloat = 12
    private static let gap: CGFloat = 10

    let title = NSTextField(labelWithString: ClaudeAsk.title)
    let allow = DialogButton(title: "Allow", role: .primary)
    let deny = DialogButton(title: ClaudeAsk.deny, role: .plain)
    private let lines = NSStackView()
    private(set) var shown: ClaudeAsk?
    var onAnswer: ((Bool) -> Void)?

    var lineTexts: [String] { shown?.lines.map(\.text) ?? [] }

    init() {
        super.init(frame: .zero)
        isHidden = true
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 6
        // No key answers, so a Return typed for a follow-up can't answer for the user.
        allow.onClick = { [weak self] in self?.onAnswer?(true) }
        deny.onClick = { [weak self] in self?.onAnswer?(false) }
        for view in [title, lines, deny, allow] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(_ ask: ClaudeAsk?) {
        shown = ask
        isHidden = ask == nil
        lines.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let ask else { return }
        for line in ask.lines { lines.addArrangedSubview(PermissionPrompt.line(line.symbol, line.text, wraps: true)) }
        allow.title = ask.button
        needsLayout = true
    }

    // The lines wrap to the card, so its height comes from the width the chat gives it.
    func height(for width: CGFloat) -> CGFloat {
        wrap(to: width)
        let body = lines.arrangedSubviews.isEmpty ? 0 : lines.fittingSize.height + Self.gap
        return Self.pad + title.intrinsicContentSize.height + Self.gap + body + allow.intrinsicContentSize.height + Self.pad
    }

    private func wrap(to width: CGFloat) {
        for case let row as NSStackView in lines.arrangedSubviews {
            (row.arrangedSubviews.last as? NSTextField)?.preferredMaxLayoutWidth = width - 2 * Self.pad - 18 - row.spacing
        }
    }

    override func layout() {
        super.layout()
        wrap(to: bounds.width)
        let inner = bounds.width - 2 * Self.pad
        let titleHeight = title.intrinsicContentSize.height
        title.frame = NSRect(x: Self.pad, y: Self.pad, width: inner, height: titleHeight)
        let linesHeight = lines.arrangedSubviews.isEmpty ? 0 : lines.fittingSize.height
        lines.frame = NSRect(x: Self.pad, y: title.frame.maxY + Self.gap, width: inner, height: linesHeight)
        let button = allow.intrinsicContentSize
        let y = bounds.height - Self.pad - button.height
        allow.frame = NSRect(x: bounds.width - Self.pad - button.width, y: y, width: button.width, height: button.height)
        let other = deny.intrinsicContentSize
        deny.frame = NSRect(x: allow.frame.minX - 6 - other.width, y: y, width: other.width, height: other.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        shape.fill()
        NSColor.labelColor.withAlphaComponent(0.12).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
}
