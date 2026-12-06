import AppKit

// Arc's link status: the hovered link's address in a pill at the bottom left of its page.
@MainActor
final class LinkStatus: RaisedCard {
    static let inset: CGFloat = 8
    static let height: CGFloat = 22
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(radius: 6, shadow: .none)
        isHidden = true
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // The pill sits over the page's own content, so clicks go through it to the page.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ text: String) {
        label.stringValue = text
        isHidden = false
    }

    func place(over page: NSRect, flipped: Bool) {
        let width = max(0, min(ceil(label.intrinsicContentSize.width) + 16, page.width / 2))
        let y = flipped ? page.maxY - Self.inset - Self.height : page.minY + Self.inset
        frame = NSRect(x: page.minX + Self.inset, y: y, width: width, height: Self.height)
        let text = label.intrinsicContentSize.height
        // The label's cell pads its text, so a frame at the intrinsic width alone cuts the address short.
        label.frame = NSRect(x: 6, y: (Self.height - text) / 2, width: max(0, width - 12), height: text)
    }
}
