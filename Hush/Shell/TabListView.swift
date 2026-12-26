import AppKit
import HushCore

// Rows track the mouse themselves rather than using an AppKit drag session, so synthetic events can drive a drag.
@MainActor
final class TabListView: NSView {
    weak var sidebar: SidebarView?
    // A private window offers no chat, so its menus leave out each Claude item.
    var offersClaude = true
    private(set) var model = SidebarModel()
    var rows: [String: TabRowView] = [:]
    var folderRows: [String: TabRowView] = [:]
    var tiles: [String: FavoriteTile] = [:]
    private var backdrops: [String: SplitBackdrop] = [:]
    private(set) var cards: [String: FolderCard] = [:]
    // Cards go under this hidden marker and folder rows over it, so a card never covers its own folder's row.
    private let floor = NSView()
    // Every row's frame for the whole list, while only the rows near the visible part have a view.
    var layout = ListLayout(.init(shelf: [], open: [], splits: [], top: 0, divider: 0, width: 0, gap: nil))
    private var items: [String: SidebarRow] = [:]
    private var folderLines: [String: ShelfLine] = [:]
    var looks: [String: SidebarFolder] = [:]
    // Rows a glide still moves, kept until it ends even when it carries them far from view.
    var gliding: Set<String> = []
    private var glides = 0
    // Rows the list held before the change, so one that scrolls into view during it doesn't fade in as if new.
    private var known: Set<String> = []
    // Each card's shown size before a glide's relayout, so the card grows from there.
    private var cardSizes: [String: CGSize] = [:]
    private var proxies: [String: RowProxy] = [:]
    private var pinnedIDs: Set<String> = []
    let newTab = TabRowView(id: "", closable: false)
    let divider = NSBox()
    let clear = FirstClickButton(title: "Clear", target: nil, action: nil)
    let spaceTitle = FadingLabel(labelWithString: "")
    var width: CGFloat = SidebarView.width
    var press: (id: String, start: NSPoint, grab: NSPoint)?
    var middlePress: String?
    var dragging = false
    var overPage = false
    var dropSpace: String?
    var slot: DropTarget?
    private(set) var pointerInWindow: NSPoint?
    // The rows move under a still pointer during a swipe while their frames stay put, so no row lights then.
    var holdsHover = false
    private weak var lit: NSView?
    // Tabs Cmd or Shift clicked besides the shown one, and the row a Shift+click counts from.
    var picks: Set<String> = []
    var anchor: String?

    enum DropTarget: Equatable {
        case before(String)
        case pinnedEnd
        case into(String)
        case open(Int)
        case favorite(Int)
    }

    let slotTile = FavoriteTile(id: "")
    let band = FavoriteBand()

    override init(frame: NSRect) {
        super.init(frame: frame)
        newTab.dimmed = true
        newTab.set(title: "New Tab", tip: MenuCommands.tip("New Tab", #selector(AppController.newTab(_:))), icon: NSImage(systemSymbolName: "plus", accessibilityDescription: "New Tab"), selected: false)
        divider.boxType = .separator
        clear.isBordered = false
        clear.hoverFill = true
        clear.bezelStyle = .regularSquare
        clear.font = .systemFont(ofSize: 11, weight: .medium)
        clear.contentTintColor = .secondaryLabelColor
        clear.toolTip = MenuCommands.tip("Close the open tabs", #selector(AppController.clearOpenTabs(_:)))
        clear.target = self
        clear.action = #selector(clearClicked)
        spaceTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        spaceTitle.textColor = .secondaryLabelColor
        spaceTitle.lineBreakMode = .byClipping
        floor.isHidden = true
        for view in [floor, spaceTitle, divider, clear, newTab] as [NSView] { addSubview(view) }
        slotTile.raises = false
        slotTile.set(title: "", icon: NSImage(), selected: true)
        slotTile.isHidden = true
        band.addSubview(slotTile)
        addSubview(band)
        newTab.onPress = { [weak self] in self?.activate(self?.newTab) ?? false }
        // Per-row areas lose their exit when a scroll swaps them out under the pointer, so one area on the list lights one row.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { pointer(event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { pointer(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { pointer(nil) }

    // A scroll moves rows under a still pointer with no mouse event, so the kept point is checked again.
    @objc func clipMoved(_ note: Notification) {
        pinBand()
        realize()
        pointer(pointerInWindow)
        sidebar?.placeFades()
    }

    // The clip's top edge in the list, which is where the band sits however far the rows have scrolled.
    var pin: CGFloat { (superview as? NSClipView)?.bounds.minY ?? 0 }

    private func pinBand() {
        let pin = pin
        if band.frame.minY != pin { band.frame.origin.y = pin }
        band.covering = pin > 0
    }

    func covered(_ point: NSPoint) -> Bool { !band.isHidden && band.frame.contains(point) }

    func tile(at point: NSPoint) -> (id: String, tile: FavoriteTile)? {
        let spot = band.convert(point, from: self)
        return tiles.first { !$0.value.isHidden && $0.value.frame.contains(spot) }.map { ($0.key, $0.value) }
    }

    func pointer(_ inWindow: NSPoint?) {
        pointerInWindow = inWindow
        var hit: NSView?
        if !holdsHover, let inWindow, let superview, !isHiddenOrHasHiddenAncestor, visibleRect.contains(convert(inWindow, from: nil)) {
            hit = hitTest(superview.convert(inWindow, from: nil))
        }
        while let view = hit, !(view is TabRowView || view is FavoriteTile) { hit = view === self ? nil : view.superview }
        guard hit !== lit else { return }
        (lit as? TabRowView)?.hovering = false
        (lit as? FavoriteTile)?.hovering = false
        (hit as? TabRowView)?.hovering = true
        (hit as? FavoriteTile)?.hovering = true
        lit = hit
    }

    private func adopt(_ row: TabRowView, below: Bool = false) {
        row.onPress = { [weak self, weak row] in self?.activate(row) ?? false }
        // The band stays the top view, so a row under it never takes its clicks.
        addSubview(row, positioned: below ? .above : .below, relativeTo: below ? floor : band)
    }

    // A click and an assistive app's press both land here. A tab row's click also starts a drag, so mouseDown keeps that part.
    func activate(_ row: TabRowView?) -> Bool {
        guard let row else { return false }
        if row === newTab {
            sidebar?.actions?.openNewTab()
        } else if rows[row.id] === row {
            sidebar?.actions?.selectTab(row.id)
        } else if folderRows[row.id] === row {
            sidebar?.actions?.toggleFolder(row.id)
        } else {
            return false
        }
        return true
    }

    @objc private func clearClicked() { sidebar?.actions?.sweepOpenTabs() }

    // The shown page can ask Leave this page? first, so the rows sweep and glide once its answer lets the tabs go.
    func clearing(_ change: () -> Void) {
        sweepOpen()
        gliding(.clear, change)
    }

    // Rows still on screen after their tabs closed, kept only while they leave.
    private(set) var leaving: [TabRowView] = []

    // The rows leave the dictionary first, so the update that drops their tabs leaves them on screen to sweep out.
    private func sweepOpen() {
        let gone = model.open.compactMap { rows.removeValue(forKey: $0.id) }.filter { !$0.isHidden }
        guard !gone.isEmpty else { return }
        for row in gone { row.leaving = true }
        leaving += gone
        Motion.sweep(gone, name: "clear", distance: 12, duration: 0.18) { [weak self] in
            for row in gone { row.removeFromSuperview() }
            self?.leaving.removeAll { row in gone.contains { $0 === row } }
        }
    }

    // The tile area as last laid out, so a drag judges the pointer against what the user sees.
    var bandHeight: CGFloat = 0
    var listTop: CGFloat { bandHeight + (spaceTitle.isHidden ? 4 : 30) }

    // A dragged tile's area keeps its height, so the list under it doesn't jump.
    private func tileBand(excluding dragged: String?, gap: DropTarget?) -> (line: [String?], grid: TileGrid) {
        var line: [String?] = model.favorites.map(\.id).filter { $0 != dragged }
        if case .favorite(let index)? = gap { line.insert(nil, at: min(index, line.count)) }
        let tile = dragged.map { id in model.favorites.contains { $0.id == id } } == true
        return (line, TileGrid(count: tile ? max(line.count, model.favorites.count) : line.count, width: width))
    }

    // The divider block is taller while Clear shows, so its text has room beside the line.
    var dividerHeight: CGFloat {
        if !model.open.isEmpty { return 18 }
        return model.shelf.isEmpty ? 0 : 10
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    // A click on a tab in a background window picks that tab, the way Safari's tab bar does.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(_ next: SidebarModel) {
        guard shift != nil || !next.sameList(as: model) else { return }
        dropMap = nil
        // Only a newly shown tab scrolls the list, so a title or audio update leaves a list the user scrolled away where it is.
        let shown = next.active != model.active ? next.active : nil
        if next.space != model.space || next.active != model.active {
            picks = []
            anchor = nil
        }
        let folding = next.space == model.space ? Self.folding(from: model.shelf, to: next.shelf) : nil
        // A split's cells take their new width at once while only positions glide, so a close that changes a split lands at once.
        let shift = self.shift == .close && next.splits != model.splits ? nil : self.shift
        var places = folding == nil && shift == nil ? [:] : shownPlaces()
        model = next
        spaceTitle.stringValue = next.spaces.first { $0.id == next.space }?.name ?? ""
        spaceTitle.isHidden = spaceTitle.stringValue.isEmpty
        let ids = Set((next.pinned + next.open).map(\.id))
        picks.formIntersection(ids)
        if let anchor, !ids.contains(anchor) { self.anchor = nil }
        var closed: [TabRowView] = []
        for (id, row) in rows where !ids.contains(id) {
            rows[id] = nil
            // The relayout below lights the row under the pointer, so a folding row must already refuse the hover.
            if shift == .close, !row.isHidden {
                row.leaving = true
                closed.append(row)
            } else {
                row.removeFromSuperview()
            }
        }
        pinnedIDs = Set(next.pinned.map(\.id))
        items = Dictionary((next.pinned + next.open).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, row) in rows { if let item = items[id] { configure(row, item) } }
        let favoriteIDs = Set(next.favorites.map(\.id))
        for (id, tile) in tiles where !favoriteIDs.contains(id) {
            tile.removeFromSuperview()
            tiles[id] = nil
        }
        for item in next.favorites {
            let tile = tiles[item.id] ?? {
                let made = FavoriteTile(id: item.id)
                made.menuProvider = { [weak self] in self?.menu(for: item.id) }
                made.onPress = { [weak self] in
                    self?.sidebar?.actions?.selectTab(item.id)
                    return self != nil
                }
                made.onAudio = { [weak self] in self?.sidebar?.actions?.toggleMute(tab: item.id) }
                band.addSubview(made)
                tiles[item.id] = made
                return made
            }()
            tile.set(title: item.tip ?? item.title, icon: item.icon, selected: item.id == next.active)
            tile.setAudio(item.audio)
            tile.setLent(item.lent, acts: item.acts || item.drives, waits: item.waits)
        }
        folderLines = Dictionary(next.shelf.filter { $0.kind != .tab }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        looks = Dictionary(next.folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, card) in cards { card.tint = looks[id]?.color }
        for (id, row) in folderRows where folderLines[id] == nil {
            row.removeFromSuperview()
            folderRows[id] = nil
        }
        for (id, row) in folderRows { if let line = folderLines[id] { configure(folder: row, line) } }
        let firsts = Set(next.splits.compactMap(\.first))
        for (id, backdrop) in backdrops where !firsts.contains(id) {
            backdrop.removeFromSuperview()
            backdrops[id] = nil
        }
        for id in firsts where backdrops[id] == nil {
            let made = SplitBackdrop()
            addSubview(made, positioned: .above, relativeTo: floor)
            backdrops[id] = made
        }
        if !dragging, folding != nil || shift != nil { prepareGlide(&places) }
        if !dragging { relayout(width: width) }
        if let folding, !dragging {
            glide(from: places, name: "folderShift", duration: folding ? 0.2 : 0.15, fadeNew: "folderItem")
        } else if let shift, !dragging {
            switch shift {
            case .clear: glide(from: places, name: "clearShift", duration: 0.15, fadeNew: nil)
            case .close: glide(from: places, name: "closeShift", duration: 0.15, fadeNew: nil)
            case .move: glide(from: places, name: "moveShift", duration: 0.2, fadeNew: "moveItem")
            case .open: glide(from: places, name: "openShift", duration: 0.2, fadeNew: "openItem")
            }
        }
        if !closed.isEmpty { fold(closed) }
        if let shown { reveal(shown) }
    }

    // A closed row leaves the dictionary but stays on screen, so it folds away under the rows gliding up over it.
    private func fold(_ gone: [TabRowView]) {
        leaving += gone
        Motion.collapse(gone, name: "closeRow", duration: 0.15) { [weak self] in
            for row in gone { row.removeFromSuperview() }
            self?.leaving.removeAll { row in gone.contains { $0 === row } }
        }
    }

    private func configure(_ row: TabRowView, _ item: SidebarRow) {
        row.set(title: item.title, tip: item.tip, icon: item.icon, selected: item.id == model.active)
        row.setLent(item.lent, acts: item.acts || item.drives, waits: item.waits)
        row.setDoing(item.doing)
        row.setAudio(item.audio)
        row.setAway(item.away)
        row.setButton(!pinnedIDs.contains(item.id) ? .close : item.loaded ? .park : .remove)
        row.picked = picks.contains(item.id)
    }

    private func configure(folder row: TabRowView, _ line: ShelfLine) {
        guard case .folder(let name, let collapsed) = line.kind else { return }
        let icon = FolderIcon.look(for: looks[line.id]?.icon)
        row.setFolder(icon, tint: looks[line.id]?.color)
        row.set(title: name, icon: icon.image, selected: false)
        row.setChevron(open: !collapsed)
    }

    func makeRow(_ id: String) -> TabRowView? {
        if let item = items[id] {
            let made = TabRowView(id: id, closable: true)
            made.onClose = { [weak self] in self?.sidebar?.actions?.closeFromList(id) }
            made.onRemove = { [weak self] in self?.sidebar?.actions?.removePinned(id) }
            made.onAudio = { [weak self] in self?.sidebar?.actions?.toggleMute(tab: id) }
            made.menuProvider = { [weak self] in self?.menu(for: id) }
            made.onRename = { [weak self] name, byKey in self?.sidebar?.actions?.renameTab(id, to: name, byKey: byKey) }
            // A hidden tab resets before it shows, so its page loads only the pinned URL.
            made.onHome = { [weak self] in
                self?.sidebar?.actions?.goHome(id)
                self?.sidebar?.actions?.selectTab(id)
            }
            adopt(made)
            rows[id] = made
            configure(made, item)
            return made
        }
        guard let line = folderLines[id] else { return nil }
        let made = TabRowView(id: id, closable: false)
        made.menuProvider = { [weak self] in self?.folderMenu(for: id) }
        made.onRename = { [weak self] name, byKey in self?.sidebar?.actions?.renameFolder(id, to: name, byKey: byKey) }
        // A tab dragged onto a folder has to draw over it, and the capture draws in subview order, not by zPosition.
        adopt(made, below: true)
        folderRows[id] = made
        configure(folder: made, line)
        return made
    }

    static let step = ListLayout.rowHeight + ListLayout.rowGap

    // The rows that get a view: those within 4 rows of the visible part, while a row keeps its view until it is 8 rows past that.
    private var near: ClosedRange<CGFloat> {
        let seen = (superview as? NSClipView)?.bounds ?? .zero
        return (seen.minY - 4 * Self.step)...(seen.maxY + 4 * Self.step)
    }

    private var held: Set<String> {
        var ids = gliding
        if let active = model.active { ids.insert(active) }
        if let id = press?.id { ids.insert(id) }
        if let row = lit as? TabRowView { ids.insert(row.id) }
        for (id, row) in rows where row.renaming { ids.insert(id) }
        for (id, row) in folderRows where row.renaming { ids.insert(id) }
        return ids
    }

    private func realize(animated: Bool = false) {
        let near = near
        let keep = (near.lowerBound - 8 * Self.step)...(near.upperBound + 8 * Self.step)
        let held = held
        for (id, row) in Array(rows) + Array(folderRows) {
            guard let frame = layout.rows[id] else {
                // The dragged row has no frame while it follows the pointer, so it keeps its view where it is.
                if dragging && id == press?.id { continue }
                if held.contains(id) {
                    row.isHidden = true
                } else {
                    row.removeFromSuperview()
                    rows[id] = nil
                    folderRows[id] = nil
                }
                continue
            }
            if !keep.overlaps(frame.minY...frame.maxY), !held.contains(id) {
                row.removeFromSuperview()
                rows[id] = nil
                folderRows[id] = nil
                continue
            }
            row.isHidden = false
            if animated { row.animator().frame = frame } else { row.frame = frame }
        }
        for id in layout.ids(in: near) where rows[id] == nil && folderRows[id] == nil {
            if let row = makeRow(id), let frame = layout.rows[id] { row.frame = frame }
        }
        for (id, card) in cards where layout.cards[id].map({ keep.overlaps($0.minY...$0.maxY) }) != true {
            card.removeFromSuperview()
            cards[id] = nil
        }
        for (id, frame) in layout.cards where keep.overlaps(frame.minY...frame.maxY) {
            if let card = cards[id] {
                if animated { card.animator().frame = frame } else { card.frame = frame }
            } else {
                makeCard(id, frame)
            }
        }
    }

    @discardableResult
    private func makeCard(_ id: String, _ frame: NSRect) -> FolderCard {
        let made = FolderCard()
        made.tint = looks[id]?.color
        made.frame = frame
        addSubview(made, positioned: .below, relativeTo: floor)
        cards[id] = made
        return made
    }

    // A row the change brings into view gets its view at its old place first, so it glides in with the rows that had one.
    private func prepareGlide(_ places: inout [ObjectIdentifier: CGPoint]) {
        let upcoming = makeLayout(excluding: nil, gap: nil)
        for id in upcoming.ids(in: near) where rows[id] == nil && folderRows[id] == nil {
            guard let old = layout.rows[id], let row = makeRow(id) else { continue }
            row.frame = old
            if let layer = row.layer { places[ObjectIdentifier(row)] = layer.position }
        }
        // A card the change brings into view starts where it was too, so it glides in with its rows.
        let keep = (near.lowerBound - 8 * Self.step)...(near.upperBound + 8 * Self.step)
        for (id, frame) in upcoming.cards where cards[id] == nil && keep.overlaps(frame.minY...frame.maxY) {
            guard let old = layout.cards[id] else { continue }
            let card = makeCard(id, old)
            if let layer = card.layer { places[ObjectIdentifier(card)] = layer.position }
        }
        cardSizes = cards.mapValues { ($0.layer?.presentation() ?? $0.layer)?.bounds.size ?? $0.frame.size }
        gliding.formUnion(rows.keys)
        gliding.formUnion(folderRows.keys)
        known = Set(layout.order)
        glides += 1
    }

    private func endGlide(after duration: CFTimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self else { return }
            glides -= 1
            guard glides == 0 else { return }
            gliding = []
            realize()
        }
    }

    // Rows far from view have no view, so assistive apps get a stand-in for each, and every row keeps one place in
    // list order whether it has a view or not, so a path an app read still names the same row when it presses.
    override func accessibilityChildren() -> [Any]? {
        let laid = Set(layout.order)
        var placed: [(y: CGFloat, element: Any)] = (super.accessibilityChildren() ?? []).compactMap { child in
            guard let view = child as? NSView else { return (0, child) }
            if let row = view as? TabRowView, laid.contains(row.id), rows[row.id] === row || folderRows[row.id] === row { return nil }
            return (view.frame.minY, child)
        }
        var kept: [String: RowProxy] = [:]
        for id in layout.order {
            guard let frame = layout.rows[id] else { continue }
            if let row = rows[id] ?? folderRows[id] {
                placed.append((frame.minY, row))
                continue
            }
            let folder = folderLines[id].flatMap { line -> String? in
                if case .folder(let name, _) = line.kind { return name }
                return nil
            }
            guard let title = items[id]?.title ?? folder else { continue }
            let proxy = proxies[id] ?? RowProxy(id: id, list: self)
            proxy.setAccessibilityLabel(title)
            proxy.setAccessibilityFrameInParentSpace(frame)
            kept[id] = proxy
            placed.append((frame.minY, proxy))
        }
        proxies = kept
        return placed.enumerated().sorted { ($0.element.y, $0.offset) < ($1.element.y, $1.offset) }.map(\.element.element)
    }

    func title(of id: String) -> String? { items[id]?.title }

    fileprivate func pressProxy(_ id: String) -> Bool {
        if items[id] != nil {
            sidebar?.actions?.selectTab(id)
        } else if folderLines[id] != nil {
            sidebar?.actions?.toggleFolder(id)
        } else {
            return false
        }
        return true
    }

    enum Shift { case clear, close, move, open }
    var shift: Shift?

    // A Clear, a close, a menu move or a new tab moves the rows around it, so updates during that change glide them.
    // A new tab lands after the open tabs, which a long list keeps under the fold or the favorites.
    func inSight(_ id: String) -> Bool {
        guard let frame = layout.rows[id], let seen = (superview as? NSClipView)?.bounds else { return false }
        return frame.minY >= seen.minY + bandHeight && frame.maxY <= seen.maxY
    }

    // A close ends its page inside the change, and the page's own close glides too, so the outer shift comes back after it.
    func gliding(_ shift: Shift, _ change: () -> Void) {
        let outer = self.shift
        self.shift = shift
        defer { self.shift = outer }
        change()
    }

    private static func folding(from old: [ShelfLine], to new: [ShelfLine]) -> Bool? {
        func states(_ lines: [ShelfLine]) -> [String: Bool] {
            var result: [String: Bool] = [:]
            for line in lines { if case .folder(_, let collapsed) = line.kind { result[line.id] = collapsed } }
            return result
        }
        let was = states(old)
        for (id, collapsed) in states(new) where was[id].map({ $0 != collapsed }) == true { return !collapsed }
        return nil
    }

    // A row mid-glide shows at its presentation place, so the next glide starts there and nothing jumps.
    private func shownPlaces() -> [ObjectIdentifier: CGPoint] {
        var places: [ObjectIdentifier: CGPoint] = [:]
        for view in subviews + band.tiles where !view.isHidden && view !== band {
            if let layer = view.layer { places[ObjectIdentifier(view)] = (layer.presentation() ?? layer).position }
        }
        return places
    }

    // A folder flipping or a tab closing or moving shifts the rows around it, so they glide to their new place while new rows fade in.
    func glide(from places: [ObjectIdentifier: CGPoint], name: String, duration: CFTimeInterval, fadeNew: String?) {
        var moves: [(view: NSView, from: CGPoint)] = []
        for view in subviews + band.tiles where !view.isHidden && view !== band {
            if let from = places[ObjectIdentifier(view)] {
                if let layer = view.layer, layer.position != from { moves.append((view, from)) }
            } else if let fadeNew, view is TabRowView || view is FavoriteTile, !((view as? TabRowView).map { known.contains($0.id) } ?? false) {
                Motion.enter(view, name: fadeNew, scale: nil, duration: 0.15)
            }
        }
        // A card that keeps its place can still grow or shrink with the rows inside, and a new one fades in with its folder's tabs.
        for (id, card) in cards {
            if let old = cardSizes[id] {
                if old != card.frame.size { Motion.stretch(card, from: old, name: "folderCard", duration: duration) }
            } else if fadeNew != nil {
                Motion.enter(card, name: "folderCard", scale: nil, duration: 0.15)
            }
        }
        cardSizes = [:]
        Motion.glide(moves, name: name, duration: duration)
        endGlide(after: duration)
    }

    // A tab shown by a key or the command bar can sit below the fold, so the list scrolls just far enough to show all of it clear of the fades.
    func reveal(_ id: String) {
        guard let frame = layout.rows[id] else { return }
        // The band covers the clip's top, so the row has to clear it as well as the fade.
        let above = EdgeFade.height + bandHeight
        // A scroll that stops inside the Space's name would cut the name in half, so it goes on to the list's start.
        let top = frame.minY - above < listTop - bandHeight ? 0 : frame.minY - above
        // New Tab sits right under the last open tab, so the scroll goes on to keep New Tab in view with it.
        let bottom = id == model.open.last?.id ? layout.newTab.maxY : frame.maxY
        scrollToVisible(NSRect(x: frame.minX, y: top, width: frame.width, height: bottom + EdgeFade.height - top))
    }

    func relayout(width: CGFloat) {
        self.width = width
        let height = place(excluding: nil, gap: nil, animated: false)
        setFrameSize(NSSize(width: width, height: max(height, superview?.bounds.height ?? 0)))
        pointer(pointerInWindow)
        sidebar?.placeFades()
    }

    func inSplit(_ id: String) -> Bool { model.splits.contains { $0.contains(id) } }

    // A dragged folder takes its contents along, so they leave the layout with it.
    func shelf(excluding dragged: String?) -> (shown: [ShelfLine], carried: [String]) {
        guard let dragged, let start = model.shelf.firstIndex(where: { $0.id == dragged }) else { return (model.shelf, []) }
        guard case .folder = model.shelf[start].kind else { return (model.shelf.filter { $0.id != dragged }, []) }
        var end = start + 1
        while end < model.shelf.count, model.shelf[end].depth > model.shelf[start].depth { end += 1 }
        return (Array(model.shelf[..<start] + model.shelf[end...]), model.shelf[start + 1..<end].map(\.id))
    }

    func makeLayout(excluding dragged: String?, gap: DropTarget?, top given: CGFloat? = nil) -> ListLayout {
        let room: ListLayout.Gap? = switch gap {
        case .before(let id)?: .before(id)
        case .pinnedEnd?: .pinnedEnd
        case .open(let index)?: .open(index)
        default: nil
        }
        let top = given ?? tileBand(excluding: dragged, gap: gap).grid.height + (spaceTitle.isHidden ? 4 : 30)
        return ListLayout(.init(shelf: shelf(excluding: dragged).shown, open: model.open.map(\.id).filter { $0 != dragged }, splits: model.splits,
                                top: top, divider: dividerHeight, width: width, gap: room))
    }

    @discardableResult
    func place(excluding dragged: String?, gap: DropTarget?, animated: Bool) -> CGFloat {
        func set(_ view: NSView, _ frame: NSRect) {
            if animated { view.animator().frame = frame } else { view.frame = frame }
        }
        let band = tileBand(excluding: dragged, gap: gap)
        let frames = band.grid.frames
        slotTile.isHidden = true
        for (index, id) in band.line.enumerated() {
            if let id {
                if let tile = tiles[id] { set(tile, frames[index]) }
            } else {
                slotTile.isHidden = false
                slotTile.frame = frames[index]
            }
        }
        bandHeight = band.grid.height
        self.band.isHidden = bandHeight == 0
        set(self.band, NSRect(x: 0, y: pin, width: width, height: bandHeight))
        self.band.covering = pin > 0
        let title = spaceTitle.intrinsicContentSize.height
        set(spaceTitle, NSRect(x: 18, y: bandHeight + (30 - title) / 2 + 2, width: width - 36, height: title))
        layout = makeLayout(excluding: dragged, gap: gap)
        for (id, backdrop) in backdrops {
            backdrop.isHidden = layout.backdrops[id] == nil
            if let frame = layout.backdrops[id] { set(backdrop, frame) }
        }
        let y = layout.dividerY
        let block = dividerHeight
        divider.isHidden = block == 0
        clear.isHidden = model.open.isEmpty
        if !clear.isHidden {
            let size = clear.intrinsicContentSize
            // The hover fill needs room around the text, so the frame grows while the text stays put.
            clear.frame = NSRect(x: width - 20 - size.width, y: y + (block - size.height) / 2 - 1, width: size.width + 12, height: size.height + 2)
            divider.frame = NSRect(x: 16, y: y + block / 2, width: clear.frame.minX - 4 - 16, height: 1)
        } else if block > 0 {
            divider.frame = NSRect(x: 16, y: y + 4, width: width - 32, height: 1)
        }
        set(newTab, layout.newTab)
        realize(animated: animated)
        return layout.height
    }

    var dropMap: TabListView.DropMap?
}

// A row with no view still shows to assistive apps as this button, and a press does what the row's click does.
@MainActor
final class RowProxy: NSAccessibilityElement {
    let id: String
    private weak var list: TabListView?

    init(id: String, list: TabListView) {
        self.id = id
        self.list = list
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityParent(list)
    }

    override func accessibilityPerformPress() -> Bool { list?.pressProxy(id) ?? false }
}

// The one row a split's cells share, so they read as one tab the way Arc draws a split.
@MainActor
final class SplitBackdrop: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.04).cgColor
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
    }
}

// Dia sets an open folder and everything in it on one panel, so a glance tells which rows belong to the folder.
final class FolderCard: NSView {
    // The folder's own color, which the card takes as a faint fill and edge.
    var tint: NSColor? { didSet { if tint != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = ListLayout.cardRadius
        layer?.borderWidth = 1
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateLayer() {
        let light = !effectiveAppearance.isDark
        if let tint {
            let mark = SpaceColor.mark(tint, in: effectiveAppearance)
            layer?.backgroundColor = mark.withAlphaComponent(light ? 0.12 : 0.18).cgColor
            layer?.borderColor = mark.withAlphaComponent(light ? 0.2 : 0.22).cgColor
            return
        }
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(light ? 0.045 : 0.1).cgColor
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(light ? 0.05 : 0.04).cgColor
    }
}
