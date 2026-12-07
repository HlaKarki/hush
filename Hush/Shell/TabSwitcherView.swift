import AppKit
import HushCore

// The Ctrl+Tab strip over the card, as in Dia: the recent tabs as page thumbnails in a row with the highlighted one marked.
@MainActor
final class TabSwitcherView: RaisedCard {
    // A tab in another Space names that Space, since the pick lands there, and a tab in a folder names the folder.
    // Claude's page is no tab at all, so its pill says whose page it is.
    enum Pill {
        case folder(String)
        case space(String, NSColor)
        case claude

        var text: String {
            switch self {
            case .folder(let name), .space(let name, _): return name
            case .claude: return "Claude"
            }
        }
    }

    struct Tile {
        let id: String
        let title: String
        let host: String
        let icon: NSImage?
        var pill: Pill?
    }

    private(set) var tiles: [Tile] = []
    var onPick: ((String) -> Void)?
    private(set) var selected = 0
    private var tileViews: [SwitcherTile] = []
    // A picture can arrive before the strip shows, so it waits here until hide.
    private var pictures: [String: NSImage] = [:]
    private var left: NSLayoutConstraint?
    private var width: NSLayoutConstraint?
    private var height: NSLayoutConstraint?

    init() {
        super.init(radius: 20, shadow: .large)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func attach(to root: NSView, over card: NSView) {
        translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(self)
        let left = leadingAnchor.constraint(equalTo: root.leadingAnchor)
        let width = widthAnchor.constraint(equalToConstant: 0)
        let height = heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([left, width, height, centerYAnchor.constraint(equalTo: card.centerYAnchor, constant: -40)])
        (self.left, self.width, self.height) = (left, width, height)
    }

    func show(_ tiles: [Tile], selected: Int, layout: SwitcherLayout) {
        self.tiles = tiles
        tileViews.forEach { $0.removeFromSuperview() }
        let frames = layout.tileFrames(tiles.count)
        tileViews = tiles.enumerated().map { index, tile in
            let view = SwitcherTile(tile, layout: layout)
            view.onClick = { [weak self] in self?.onPick?(tile.id) }
            view.frame = frames[index]
            view.thumb.picture = pictures[tile.id]
            addSubview(view)
            return view
        }
        left?.constant = layout.x
        width?.constant = layout.width
        height?.constant = layout.height
        select(selected)
        isHidden = false
    }

    func setPicture(_ image: NSImage, for id: String) {
        pictures[id] = image
        guard let index = tiles.firstIndex(where: { $0.id == id }), tileViews.indices.contains(index) else { return }
        tileViews[index].thumb.picture = image
    }

    func select(_ index: Int) {
        selected = index
        for (i, view) in tileViews.enumerated() { view.highlighted = i == index }
    }

    var listedTiles: [NSView] { tileViews }
    var thumbs: [NSView] { tileViews.map(\.thumb) }
    var pictured: [Bool] { tileViews.map { $0.thumb.picture != nil } }
    var hosts: [String?] { tileViews.map { $0.thumb.showsHost ? $0.thumb.host : nil } }

    func hide() {
        isHidden = true
        tileViews.forEach { $0.removeFromSuperview() }
        tileViews = []
        tiles = []
        pictures = [:]
    }
}

@MainActor
private final class SwitcherTile: NSView {
    var highlighted = false {
        didSet {
            label.textColor = highlighted ? .labelColor : .secondaryLabelColor
            needsDisplay = true
        }
    }
    var onClick: (() -> Void)?
    let thumb: SwitcherThumb
    private let label = FadingLabel(labelWithString: "")

    init(_ tile: TabSwitcherView.Tile, layout: SwitcherLayout) {
        thumb = SwitcherThumb(tile)
        super.init(frame: .zero)
        thumb.frame = layout.thumbnailFrame
        let line = layout.labelFrame
        let icon = NSImageView(image: tile.icon ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)!)
        icon.imageScaling = .scaleProportionallyDown
        icon.contentTintColor = tile.icon == nil ? .secondaryLabelColor : nil
        icon.frame = NSRect(x: line.minX + 2, y: line.minY + 1, width: 16, height: 16)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.stringValue = tile.title.isEmpty ? "Untitled" : tile.title
        label.lineBreakMode = .byClipping
        label.textColor = .secondaryLabelColor
        label.frame = NSRect(x: line.minX + 24, y: line.minY, width: line.width - 24, height: line.height)
        addSubview(thumb)
        addSubview(icon)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    // The fill paints in draw, so a test capture shows it.
    override func draw(_ dirtyRect: NSRect) {
        guard highlighted else { return }
        NSColor.labelColor.withAlphaComponent(0.14).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
    }

    // The label would swallow the click, so the tile hit-tests as one piece.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    // A test window is never key, so AppKit drops the click without this.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

// A tile's picture of its page, or its icon and host on a plain fill while the engine has none, with the pill on top.
@MainActor
private final class SwitcherThumb: NSView {
    private static let radius: CGFloat = 8
    var picture: NSImage? { didSet { needsDisplay = true } }
    let host: String
    private let icon: NSImage?
    private let pill: TabSwitcherView.Pill?

    init(_ tile: TabSwitcherView.Tile) {
        host = tile.host
        icon = tile.icon
        pill = tile.pill
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        if let picture { drawPicture(picture) } else { drawPlain() }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.labelColor.withAlphaComponent(0.14).setStroke()
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: Self.radius, yRadius: Self.radius)
        edge.lineWidth = 0.5
        edge.stroke()
        if let pill { draw(pill) }
    }

    // The picture fills the tile from the page's top, so a tall picture loses its bottom and a wide one its sides.
    private func drawPicture(_ picture: NSImage) {
        let size = picture.size
        guard size.width > 0, size.height > 0 else { return drawPlain() }
        let scale = max(bounds.width / size.width, bounds.height / size.height)
        let part = NSSize(width: bounds.width / scale, height: bounds.height / scale)
        let from = NSRect(x: (size.width - part.width) / 2, y: size.height - part.height, width: part.width, height: part.height)
        picture.draw(in: bounds, from: from, operation: .sourceOver, fraction: 1, respectFlipped: true,
                     hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }

    // The pill covers the top 24 pt, so the icon and host center in the room under it.
    private var clear: CGFloat { pill == nil ? 0 : 24 }
    private var iconSide: CGFloat { min(32, (bounds.height / 3).rounded()) }
    private var hostHeight: CGFloat { ceil(NSAttributedString(string: host, attributes: Self.hostAttributes).size().height) }
    // A shrunk tile under a pill has room for the icon alone, so the host goes.
    var showsHost: Bool { picture == nil && !host.isEmpty && bounds.height - clear >= iconSide + 6 + hostHeight + 8 }

    private func drawPlain() {
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        bounds.fill()
        let side = iconSide
        let textHeight = showsHost ? hostHeight + 6 : 0
        let top = (clear + (bounds.height - clear - side - textHeight) / 2).rounded()
        let box = NSRect(x: ((bounds.width - side) / 2).rounded(), y: top, width: side, height: side)
        if let icon {
            icon.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                      hints: [.interpolation: NSImageInterpolation.high.rawValue])
        } else if let globe = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: side * 0.75, weight: .regular).applying(.init(hierarchicalColor: .tertiaryLabelColor))) {
            let fit = globe.size
            globe.draw(in: NSRect(x: box.midX - fit.width / 2, y: box.midY - fit.height / 2, width: fit.width, height: fit.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        guard showsHost else { return }
        NSAttributedString(string: host, attributes: Self.hostAttributes)
            .draw(in: NSRect(x: 8, y: box.maxY + 6, width: bounds.width - 16, height: hostHeight))
    }

    private static var hostAttributes: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingMiddle
        return [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style]
    }

    // The pill sits on a page's picture in either appearance, so it stays white with dark text.
    private func draw(_ pill: TabSwitcherView.Pill) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let name = NSAttributedString(string: pill.text, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.black.withAlphaComponent(0.85), .paragraphStyle: style,
        ])
        let mark: CGFloat = 12
        let room = bounds.width - 12 - 6 - mark - 4 - 7
        guard room > 12 else { return }
        let textWidth = min(ceil(name.size().width), room)
        let box = NSRect(x: 6, y: 6, width: 6 + mark + 4 + textWidth + 7, height: 18)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        NSColor.white.withAlphaComponent(0.96).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        NSGraphicsContext.restoreGraphicsState()
        let slot = NSRect(x: box.minX + 6, y: box.minY + 3, width: mark, height: mark)
        switch pill {
        case .folder:
            if let glyph = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .medium).applying(.init(hierarchicalColor: NSColor.black.withAlphaComponent(0.55)))) {
                let fit = glyph.size
                glyph.draw(in: NSRect(x: slot.midX - fit.width / 2, y: slot.midY - fit.height / 2, width: fit.width, height: fit.height),
                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        case .space(_, let color):
            color.setFill()
            NSBezierPath(ovalIn: slot.insetBy(dx: 2.5, dy: 2.5)).fill()
        case .claude:
            ClaudeMark.clay.setFill()
            NSBezierPath(ovalIn: slot.insetBy(dx: 2.5, dy: 2.5)).fill()
        }
        let textHeight = ceil(name.size().height)
        name.draw(in: NSRect(x: slot.maxX + 4, y: box.midY - textHeight / 2, width: textWidth, height: textHeight))
    }
}
