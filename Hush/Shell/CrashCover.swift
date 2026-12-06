import AppKit

// Covers a tab whose renderer went away, the way Chrome shows its sad tab, with one way back: Reload.
@MainActor
final class CrashCover: NSView {
    let title = NSTextField(labelWithString: "")
    let line = NSTextField(labelWithString: "")
    let reload = DialogButton(title: "Reload", role: .primary)
    var onReload: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        let icon = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 28, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        line.font = .systemFont(ofSize: 13)
        line.textColor = .secondaryLabelColor
        line.lineBreakMode = .byTruncatingMiddle
        line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // No key presses it, so Return in the address field still opens what the user typed. Cmd+R reloads too.
        reload.onClick = { [weak self] in self?.onReload?() }
        let stack = NSStackView(views: [icon, title, line, reload])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(12, after: icon)
        stack.setCustomSpacing(16, after: line)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ crash: PageCrash?, host: String?) {
        guard let crash else {
            isHidden = true
            return
        }
        title.stringValue = crash == .outOfMemory ? "This page ran out of memory" : "This page crashed"
        line.stringValue = "Reload to open \(host ?? "it") again."
        isHidden = false
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}
