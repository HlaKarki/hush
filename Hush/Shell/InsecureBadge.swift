import AppKit

// Marks an address pill whose page came over a connection that isn't secure.
@MainActor
final class InsecureBadge: NSView {
    static let lockWidth: CGFloat = 14
    static let height: CGFloat = 16
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "Not Secure")
    var text: String { label.stringValue }
    // A narrow pill keeps the lock and drops the words, so the address still has room to read.
    var compact = false {
        didSet {
            guard compact != oldValue else { return }
            label.isHidden = compact
            invalidateIntrinsicContentSize()
        }
    }

    init() {
        super.init(frame: .zero)
        icon.image = NSImage(systemSymbolName: "lock.slash", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        icon.contentTintColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        toolTip = "This site doesn't use a secure connection, so others on the network can see what you type."
        isHidden = true
        addSubview(icon)
        addSubview(label)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(label.stringValue)
        setAccessibilityHelp(toolTip)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var words: NSSize {
        let size = label.cell?.cellSize ?? label.intrinsicContentSize
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    var fullWidth: CGFloat { Self.lockWidth + 2 + words.width }
    override var intrinsicContentSize: NSSize { NSSize(width: compact ? Self.lockWidth : fullWidth, height: Self.height) }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 0, y: ((bounds.height - 14) / 2).rounded(), width: 14, height: 14)
        label.frame = NSRect(x: 16, y: ((bounds.height - words.height) / 2).rounded(), width: words.width, height: words.height)
    }
}
