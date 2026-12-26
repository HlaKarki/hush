import AppKit

// The favorites belong to the window, so their band stays at the clip's top while a Space's rows scroll under it.
@MainActor
final class FavoriteBand: NSView {
    var color: () -> NSColor = { .windowBackgroundColor } { didSet { fill.needsDisplay = true } }
    // The band hides rows only once they go under it, so at rest it is see-through and a tint blend shows one color.
    var covering = false { didSet { if covering != oldValue { fill.needsDisplay = true } } }
    // A color blend cross-fades whatever paints the color, so the paint is a view of its own and the tiles stay solid.
    private(set) lazy var fill = BandFill(band: self)
    var tiles: [NSView] { subviews.filter { $0 !== fill } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
        fill.autoresizingMask = [.width, .height]
        addSubview(fill)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    // The strip between the tiles is bare sidebar, so a first click on it reaches the list like one beside the rows.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

}

@MainActor
final class BandFill: NSView {
    private unowned let band: FavoriteBand

    init(band: FavoriteBand) {
        self.band = band
        super.init(frame: band.bounds)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard band.covering else { return }
        band.color().setFill()
        bounds.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

// One of Arc's Favorites: the site's icon on a tile above the Space's name, with the title on hover.
@MainActor
final class FavoriteTile: NSView {
    let id: String
    private let icon = NSImageView()
    private(set) var title = ""
    private(set) var selected = false
    private(set) var hasIcon = false
    var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    var pressed = false { didSet { if pressed != oldValue { placeShade() } } }
    // The empty slot a drag opens is a hole to drop into, so it stays flat.
    var raises = true
    private var shade: RowShade?
    var raised: Bool { selected && raises }
    let audioButton = FirstClickButton()
    private(set) var audio: TabAudio?
    let lentBadge = NSImageView()
    var menuProvider: (() -> NSMenu?)?
    var onPress: (() -> Bool)?
    var onAudio: (() -> Void)?

    init(id: String) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        audioButton.isBordered = false
        audioButton.bezelStyle = .regularSquare
        audioButton.contentTintColor = .secondaryLabelColor
        audioButton.target = self
        audioButton.action = #selector(audioClicked)
        audioButton.isHidden = true
        lentBadge.contentTintColor = .secondaryLabelColor
        lentBadge.isHidden = true
        for view in [icon, lentBadge, audioButton] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    private var waits: String?
    override func accessibilityLabel() -> String? { [title, waits].compactMap(\.self).joined(separator: ", ") }
    override func isAccessibilitySelected() -> Bool { selected }
    override func accessibilityPerformPress() -> Bool { onPress?() ?? false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // The tile takes every click but its speaker's, so the list above handles selection and drags.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === audioButton || hit.isDescendant(of: audioButton) ? hit : self
    }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    func set(title: String, icon image: NSImage?, selected: Bool) {
        self.title = title
        toolTip = title
        hasIcon = image != nil
        let shown = image ?? NSImage.globe
        if icon.image !== shown { icon.image = shown }
        icon.contentTintColor = image == nil ? .secondaryLabelColor : nil
        if self.selected != selected {
            self.selected = selected
            placeShade()
        }
    }

    private func placeShade() {
        RowShade.place(&shade, in: self, radius: 10, raised: raised, pressed: pressed)
    }

    func setAudio(_ next: TabAudio?) {
        guard next != audio else { return }
        audio = next
        let badge = TabBadge.audio(next, small: true)
        audioButton.image = badge.image
        audioButton.toolTip = badge.tip
        audioButton.isHidden = next == nil
    }

    func setLent(_ name: String?, acts: Bool, waits: String?) {
        let badge = TabBadge.lent(name, acts: acts, waits: waits, small: true)
        self.waits = waits
        lentBadge.image = badge.image
        lentBadge.toolTip = badge.tip
        lentBadge.contentTintColor = badge.tint
        lentBadge.isHidden = name == nil
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: (bounds.width - 20) / 2, y: (bounds.height - 20) / 2, width: 20, height: 20)
        lentBadge.frame = NSRect(x: 3, y: bounds.height - 19, width: 16, height: 16)
        audioButton.frame = NSRect(x: bounds.width - 19, y: bounds.height - 19, width: 16, height: 16)
        shade?.frame = bounds.insetBy(dx: -RowShade.reach, dy: -RowShade.reach)
    }

    @objc private func audioClicked() { onAudio?() }

    override func updateLayer() {
        let alpha: CGFloat = (selected ? 0.16 : hovering ? 0.1 : 0.06) + (pressed ? 0.05 : 0)
        layer?.backgroundColor = raised ? nil : NSColor.labelColor.withAlphaComponent(alpha).cgColor
    }
}
