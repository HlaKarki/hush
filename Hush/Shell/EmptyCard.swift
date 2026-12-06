import AppKit
import HushCore

final class EmptyCard: NSView {
    struct Tile: Equatable {
        let id: String
        let title: String
        let icon: NSImage?
    }

    struct Content: Equatable {
        var tiles: [Tile] = []
        var recent: [EmptyTab.Page] = []
    }

    static let width: CGFloat = 460
    static let tilesPerRow = 6
    let search = SearchPlate()
    let header = NSTextField(labelWithString: "Pick up where you left off")
    private(set) var tiles: [TileButton] = []
    private(set) var rows: [RecentRow] = []
    private(set) var content: Content?
    private let stack = NSStackView()
    private let grid = NSStackView()
    private let list = NSStackView()
    var onNewTab: (() -> Void)?
    var onTile: ((String) -> Void)?
    var onRecent: ((EmptyTab.Page) -> Void)?
    var pageIcon: ((String, @escaping (NSImage) -> Void) -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        search.target = self
        search.action = #selector(searchClicked)
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .tertiaryLabelColor
        header.attributedStringValue = NSAttributedString(string: header.stringValue.uppercased(),
                                                          attributes: [.kern: 0.66, .font: header.font!, .foregroundColor: NSColor.tertiaryLabelColor])
        header.setAccessibilityLabel("Pick up where you left off")
        grid.orientation = .vertical
        grid.spacing = 14
        list.orientation = .vertical
        list.spacing = 0
        let heading = NSStackView(views: [header])
        heading.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 0)
        heading.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 0
        for view in [search, grid, heading, list] as [NSView] { stack.addArrangedSubview(view) }
        stack.setCustomSpacing(34, after: search)
        stack.setCustomSpacing(34, after: grid)
        stack.setCustomSpacing(8, after: heading)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.widthAnchor.constraint(equalToConstant: Self.width),
            heading.widthAnchor.constraint(equalToConstant: Self.width),
            list.widthAnchor.constraint(equalToConstant: Self.width),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ next: Content, tint: NSColor) {
        search.tint = tint
        if next != content {
            content = next
            rebuild(next)
        }
        guard isHidden else { return }
        isHidden = false
        Motion.enter(self, name: "emptyCard", scale: 0.98, duration: 0.2)
    }

    private func rebuild(_ content: Content) {
        for view in grid.arrangedSubviews + list.arrangedSubviews { view.removeFromSuperview() }
        tiles = content.tiles.prefix(EmptyTab.tileLimit).map { tile in
            let button = TileButton(id: tile.id, title: tile.title, icon: tile.icon)
            button.target = self
            button.action = #selector(tileClicked(_:))
            return button
        }
        for start in stride(from: 0, to: tiles.count, by: Self.tilesPerRow) {
            let line = NSStackView(views: Array(tiles[start..<min(start + Self.tilesPerRow, tiles.count)]))
            // Six 64 pt tiles have to fit the 460 pt column, so the gap can't pass 15 pt.
            line.spacing = 15
            grid.addArrangedSubview(line)
        }
        let reopenKey = MenuCommands.tip("Reopen Closed Tab", #selector(AppController.reopenTab(_:)))
        rows = content.recent.enumerated().map { index, page in
            let row = RecentRow(page: page)
            row.toolTip = index == 0 && page.kind == .closed ? reopenKey + "\n" + page.url : page.url
            row.target = self
            row.action = #selector(rowClicked(_:))
            pageIcon?(page.url) { [weak row] image in row?.icon = image }
            return row
        }
        for row in rows {
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        }
        grid.isHidden = tiles.isEmpty
        header.superview?.isHidden = rows.isEmpty
        list.isHidden = rows.isEmpty
        stack.setCustomSpacing(tiles.isEmpty ? 0 : 34, after: grid)
        stack.setCustomSpacing(tiles.isEmpty && rows.isEmpty ? 0 : 34, after: search)
    }

    @objc private func searchClicked() { onNewTab?() }
    @objc private func tileClicked(_ sender: TileButton) { onTile?(sender.id) }
    // Unarchiving rebuilds this list before the tab shows, so the action waits for the click to end or AppKit tracks a freed row.
    @objc private func rowClicked(_ sender: RecentRow) {
        let page = sender.page
        DispatchQueue.main.async { [weak self] in self?.onRecent?(page) }
    }
}

// The field only opens the command bar, so it draws a field and stays a button.
final class SearchPlate: FirstClickButton {
    static let placeholder = "Search or enter address"
    var tint: NSColor = .secondaryLabelColor { didSet { if tint != oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        title = Self.placeholder
        isBordered = false
        hoverFill = true
        toolTip = MenuCommands.tip("New Tab", #selector(AppController.newTab(_:)))
        setAccessibilityLabel(Self.placeholder)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: EmptyCard.width),
            heightAnchor.constraint(equalToConstant: 46),
        ])
        updateShadow()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var light: Bool { !effectiveAppearance.isDark }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateShadow()
        needsDisplay = true
    }

    // A white field on a white card shows only by its shadow, so only a light window gets one.
    private func updateShadow() {
        guard light else { return shadow = nil }
        let made = NSShadow()
        made.shadowColor = NSColor.black.withAlphaComponent(0.08)
        made.shadowBlurRadius = 10
        made.shadowOffset = NSSize(width: 0, height: -2)
        shadow = made
    }

    override func draw(_ dirtyRect: NSRect) {
        let plate = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        let raise: CGFloat = isHighlighted ? 0.06 : lit ? 0.03 : 0
        (light ? NSColor.white.blended(withFraction: raise * 2, of: .black) ?? .white
               : NSColor.labelColor.withAlphaComponent(0.07 + raise)).setFill()
        plate.fill()
        NSColor.labelColor.withAlphaComponent(lit ? 0.16 : 0.1).setStroke()
        plate.lineWidth = 1
        plate.stroke()
        let glass = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium).applying(.init(paletteColors: [tint])))
        if let glass {
            let size = glass.size
            glass.draw(in: NSRect(x: 16, y: (bounds.height - size.height) / 2, width: size.width, height: size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let text = NSAttributedString(string: Self.placeholder, attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.tertiaryLabelColor])
        let size = text.size()
        text.draw(at: NSPoint(x: 44, y: (bounds.height - size.height) / 2))
    }
}

final class TileButton: FirstClickButton {
    let id: String
    private let icon: NSImage?
    var picked = false { didSet { if picked != oldValue { needsDisplay = true } } }

    init(id: String, title: String, icon: NSImage?, width: CGFloat = 64) {
        self.id = id
        self.icon = icon
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        hoverFill = true
        toolTip = title
        setAccessibilityLabel(title)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: 72),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let plate = NSRect(x: (bounds.width - 52) / 2, y: isFlipped ? 0 : bounds.height - 52, width: 52, height: 52)
        let fill = picked ? NSColor(cgColor: RowFill.selected.color(in: self)) ?? .labelColor
                          : NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.16 : lit ? 0.12 : 0.07)
        fill.setFill()
        NSBezierPath(roundedRect: plate, xRadius: 14, yRadius: 14).fill()
        let mark = NSRect(x: plate.midX - 12, y: plate.midY - 12, width: 24, height: 24)
        if let icon {
            icon.draw(in: mark, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            let letter = NSAttributedString(string: String(title.prefix(1)).uppercased(),
                                            attributes: [.font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor])
            let size = letter.size()
            letter.draw(at: NSPoint(x: plate.midX - size.width / 2, y: plate.midY - size.height / 2))
        }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let name = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
                                                                   .paragraphStyle: style])
        name.draw(with: NSRect(x: 0, y: isFlipped ? 58 : 0, width: bounds.width, height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

final class RecentRow: FirstClickButton {
    let page: EmptyTab.Page
    var icon: NSImage? { didSet { needsDisplay = true } }

    init(page: EmptyTab.Page) {
        self.page = page
        super.init(frame: .zero)
        title = page.title
        isBordered = false
        hoverFill = true
        setAccessibilityLabel(page.title)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 34).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        if lit {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.12 : 0.07).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        let mark = NSRect(x: 10, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let shown = icon ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular).applying(.init(paletteColors: [.tertiaryLabelColor])))
        shown?.draw(in: mark, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let site = NSAttributedString(string: page.site, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.tertiaryLabelColor])
        let siteWidth = min(ceil(site.size().width), 160)
        let right = bounds.width - 10
        site.draw(with: NSRect(x: right - siteWidth, y: (bounds.height - 15) / 2, width: siteWidth, height: 15),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let name = NSAttributedString(string: page.title, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
                                                                        .paragraphStyle: style])
        name.draw(with: NSRect(x: 36, y: (bounds.height - 17) / 2, width: max(0, right - siteWidth - 12 - 36), height: 17),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
