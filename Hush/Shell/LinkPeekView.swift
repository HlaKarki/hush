import AppKit

@MainActor
final class LinkPeekView: NSView {
    static let barHeight: CGFloat = 36

    let card = PeekCardView()
    let closeButton: FirstClickButton
    let expandButton: FirstClickButton
    private let titleLabel = NSTextField(labelWithString: "")
    var onClose: (() -> Void)?
    var onExpand: (() -> Void)?
    private(set) var leaving = false
    // A show or hide during a fade bumps this, so the old fade's end leaves the new Peek alone.
    private var shows = 0

    init() {
        closeButton = Self.button("xmark", label: "Close Peek")
        expandButton = Self.button("arrow.up.left.and.arrow.down.right", label: "Open in New Tab")
        expandButton.toolTip = MenuCommands.tip("Open in New Tab", #selector(AppController.expandPeek(_:)))
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        closeButton.target = self
        closeButton.action = #selector(close)
        expandButton.target = self
        expandButton.action = #selector(expand)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.cell?.truncatesLastVisibleLine = true
        card.bar.addSubview(closeButton)
        card.bar.addSubview(expandButton)
        card.bar.addSubview(titleLabel)
        addSubview(card)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private static func button(_ symbol: String, label: String) -> FirstClickButton {
        .icon(symbol, label, bezel: .accessoryBarAction)
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    // A Peek fading out takes no clicks, so a click there reaches the page under it.
    override func hitTest(_ point: NSPoint) -> NSView? { leaving ? nil : super.hitTest(point) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.28).cgColor
        card.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        card.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.15).cgColor
    }

    // The card swallows its own clicks, so only a click on the dim reaches here.
    override func mouseDown(with event: NSEvent) { onClose?() }

    override func layout() {
        super.layout()
        let side = max(28, (bounds.width * 0.07).rounded())
        card.frame = NSRect(x: side, y: 22, width: max(0, bounds.width - side * 2), height: max(0, bounds.height - 44))
        let width = card.bounds.width
        closeButton.frame = NSRect(x: 8, y: 6, width: 24, height: 24)
        expandButton.frame = NSRect(x: width - 32, y: 6, width: 24, height: 24)
        titleLabel.frame = NSRect(x: 44, y: 9, width: max(0, width - 88), height: 18)
    }

    func show(_ host: NSView) {
        let entering = isHidden || leaving
        endLeave()
        card.pageArea.subviews.forEach { $0.removeFromSuperview() }
        host.translatesAutoresizingMaskIntoConstraints = true
        host.autoresizingMask = [.width, .height]
        host.frame = card.pageArea.bounds
        card.pageArea.addSubview(host)
        isHidden = false
        needsLayout = true
        if entering { Motion.enter(self, name: "peek", scale: 0.97, duration: 0.25, grow: card) }
    }

    func update(title: String, url: URL?) {
        let text = NSMutableAttributedString(string: title.isEmpty ? (url?.absoluteString ?? "") : title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor,
        ])
        if let host = url?.host(), !title.isEmpty {
            text.append(NSAttributedString(string: "  " + host, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        titleLabel.attributedStringValue = text
    }

    func pageFrame(in view: NSView) -> NSRect { view.convert(card.pageArea.bounds, from: card.pageArea) }

    func hide() {
        endLeave()
        isHidden = true
        card.pageArea.subviews.forEach { $0.removeFromSuperview() }
    }

    // The page stays in the card while it fades, so done closes it only once the card is gone.
    func leave(done: @escaping @MainActor () -> Void) {
        leaving = true
        let show = shows
        Motion.exit(self, name: "peek", duration: 0.15) { [weak self] in
            if let self, self.shows == show { self.hide() }
            done()
        }
    }

    private func endLeave() {
        shows += 1
        leaving = false
        layer?.removeAnimation(forKey: "hush.exit")
        alphaValue = 1
    }

    @objc private func close() { onClose?() }
    @objc private func expand() { onExpand?() }
}

@MainActor
final class PeekCardView: NSView {
    let bar = NSView()
    let pageArea = NSView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        addSubview(bar)
        addSubview(pageArea)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}

    override func layout() {
        super.layout()
        bar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: LinkPeekView.barHeight)
        pageArea.frame = NSRect(x: 0, y: LinkPeekView.barHeight, width: bounds.width,
                                height: max(0, bounds.height - LinkPeekView.barHeight))
    }
}
