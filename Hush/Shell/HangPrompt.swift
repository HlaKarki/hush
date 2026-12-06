import AppKit

// Asks the user what to do with a tab that stopped responding, at the top center of its page the way Chrome's tab dialog sits.
@MainActor
final class HangPrompt: RaisedCard {
    let title = NSTextField(labelWithString: "")
    let line = NSTextField(labelWithString: "Wait for it, or reload it and lose anything unsaved.")
    let wait = DialogButton(title: "Wait", role: .plain)
    let reload = DialogButton(title: "Reload", role: .primary)
    var onWait: (() -> Void)?
    var onReload: (() -> Void)?

    static let width: CGFloat = 340

    init() {
        super.init(radius: 10)
        isHidden = true
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        line.font = .systemFont(ofSize: 13)
        line.textColor = .secondaryLabelColor
        line.lineBreakMode = .byWordWrapping
        line.preferredMaxLayoutWidth = Self.width - 28
        // No key answers, so a Return typed for the page can't answer for the user.
        wait.onClick = { [weak self] in self?.onWait?() }
        reload.onClick = { [weak self] in self?.onReload?() }
        let buttons = NSStackView(views: [NSView(), wait, reload])
        buttons.spacing = 6
        let stack = NSStackView(views: [title, line, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(14, after: line)
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            title.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -28),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // Each stage refresh calls this, so it answers true only when a hidden prompt shows.
    func show(host: String?, hung: Bool) -> Bool {
        title.stringValue = "\(host ?? "This page") isn't responding"
        title.toolTip = host
        let appears = isHidden && hung
        isHidden = !hung
        return appears
    }

    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}
