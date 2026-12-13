import AppKit

@MainActor
final class ExtensionNote: RaisedCard {
    static let seconds = 6.0
    private let label = NSTextField(labelWithString: "")
    let arrow = NSImageView(image: NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil) ?? NSImage())
    private var shows = 0
    private(set) var text = ""

    init() {
        super.init(radius: 10)
        isHidden = true
        label.font = .systemFont(ofSize: 12, weight: .medium)
        arrow.contentTintColor = .secondaryLabelColor
        arrow.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        addSubview(arrow)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ words: String, under anchor: NSView, in root: NSView) {
        text = words
        label.stringValue = words
        label.sizeToFit()
        let size = NSSize(width: 12 + label.frame.width + 6 + 14 + 12, height: 28)
        let box = anchor.convert(anchor.bounds, to: root)
        let x = min(max(box.midX + 19 - size.width, 8), max(root.bounds.width - size.width - 8, 8))
        let y = root.isFlipped ? box.maxY + 6 : box.minY - 6 - size.height
        frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
        arrow.frame = NSRect(x: min(max(box.midX - x - 7, 12 + label.frame.width + 6), size.width - 26), y: (size.height - 14) / 2, width: 14, height: 14)
        label.frame.origin = NSPoint(x: 12, y: (size.height - label.frame.height) / 2)
        isHidden = false
        Motion.enter(self, name: "extensionNote", scale: 0.97, duration: 0.18)
        shows += 1
        let mine = shows
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.seconds) { [weak self] in
            guard let self, shows == mine else { return }
            dismiss()
        }
    }

    func dismiss() {
        shows += 1
        isHidden = true
        text = ""
    }
}
