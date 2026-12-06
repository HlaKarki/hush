import AppKit
import HushCore

// The tabs a chat reads, as one row of chips over the question field.
@MainActor
final class ChipRow: NSView {
    struct Chip: Equatable {
        let tab: String
        let title: String
        let icon: NSImage?
        let removable: Bool
    }

    static let height: CGFloat = 24
    private static let gap: CGFloat = 4
    private(set) var views: [ChipView] = []
    var onRemove: ((String) -> Void)?

    override var isFlipped: Bool { true }

    // A title update redraws the panel many times a minute, so a chip keeps its view while its tab stays in the row.
    func show(_ chips: [Chip]) {
        guard chips != views.map(\.chip) else { return }
        let old = Dictionary(views.map { ($0.chip.tab, $0) }, uniquingKeysWith: { first, _ in first })
        views = chips.map { chip in
            let view = old[chip.tab] ?? ChipView()
            view.show(chip)
            view.onRemove = { [weak self] in self?.onRemove?(chip.tab) }
            if view.superview == nil { addSubview(view) }
            return view
        }
        for view in old.values where !views.contains(where: { $0 === view }) { view.removeFromSuperview() }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let room = bounds.width
        let widths = ChipLayout.widths(natural: views.map(\.natural), room: room, gap: Self.gap, least: ChipView.least,
                                       titled: ChipView.titled, most: ChipView.most)
        var x: CGFloat = 0
        for (view, width) in zip(views, widths) {
            view.frame = NSRect(x: x, y: 0, width: width, height: Self.height)
            x += width + Self.gap
        }
    }

    func pointer(_ inWindow: NSPoint) {
        for view in views { view.pointer(inWindow) }
    }
}

// A chip can be too narrow for a title, so its X takes the icon's place under the pointer and every chip removes the same way.
@MainActor
final class ChipView: HoverView {
    static let least: CGFloat = 26
    static let titled: CGFloat = 56
    static let most: CGFloat = 150
    private static let icon: CGFloat = 14
    private static let inset: CGFloat = 6
    private static let gap: CGFloat = 5
    private static let tail: CGFloat = 8
    private(set) var chip = ChipRow.Chip(tab: "", title: "", icon: nil, removable: false)
    private let icon = NSImageView()
    let title = FadingLabel(labelWithString: "")
    let close = FirstClickButton()
    var hovering: Bool { hovered }
    var onRemove: (() -> Void)?

    var natural: CGFloat { Self.inset + Self.icon + Self.gap + ceil(title.cell?.cellSize.width ?? 0) + Self.tail }
    var titleShown: Bool { !title.isHidden }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.textColor = .secondaryLabelColor
        title.lineBreakMode = .byClipping
        close.bare("xmark", "Remove from Chat", point: 8, weight: .bold)
        close.target = self
        close.action = #selector(closePressed)
        close.isHidden = true
        for view in [icon, title, close] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hovering ? 0.1 : 0.06).cgColor
    }

    func show(_ chip: ChipRow.Chip) {
        self.chip = chip
        let shown = chip.icon ?? NSImage.globe
        if icon.image !== shown { icon.image = shown }
        icon.contentTintColor = .secondaryLabelColor
        title.stringValue = chip.title
        toolTip = chip.title
        if !chip.removable { clearHover() }
        swap()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let y = (bounds.height - Self.icon) / 2
        // An icon alone sits in the middle of its chip.
        let lone = bounds.width < Self.titled
        let x = lone ? (bounds.width - Self.icon) / 2 : Self.inset
        icon.frame = NSRect(x: x, y: y, width: Self.icon, height: Self.icon)
        close.frame = icon.frame.insetBy(dx: -2, dy: -2)
        title.isHidden = lone
        let height = ceil(title.cell?.cellSize.height ?? 15)
        let start = Self.inset + Self.icon + Self.gap
        title.frame = NSRect(x: start, y: (bounds.height - height) / 2, width: max(0, bounds.width - start - Self.tail + 2), height: height)
    }

    override func pointer(_ inWindow: NSPoint) {
        if chip.removable { super.pointer(inWindow) } else { clearHover() }
    }

    override func hoverChanged() {
        swap()
        super.hoverChanged()
    }

    private func swap() {
        close.isHidden = !hovering
        icon.isHidden = hovering
    }

    @objc private func closePressed() { onRemove?() }
}
