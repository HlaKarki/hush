import AppKit
import HushCore

// The list's mouse handling: the drop map, the target under a drag, selection and the press, drag and release of a row.
extension TabListView {
    // What a drag judges the pointer against: the rows without the dragged one, which only change with the model, the list's top or its width.
    struct DropMap {
        let dragged: String
        let top: CGFloat
        let width: CGFloat
        let shown: [ShelfLine]
        let shelfRuns: [(index: Int, ids: [String])]
        let shelfTops: [CGFloat]
        let openRuns: [(index: Int, ids: [String])]
        let openTops: [CGFloat]
        let openCount: Int
        let pinnedEnd: CGFloat
    }

    private func dropMap(excluding dragged: String) -> DropMap {
        if let map = dropMap, map.dragged == dragged, map.top == listTop, map.width == width { return map }
        let open = model.open.map(\.id).filter { $0 != dragged }
        let shown = shelf(excluding: dragged).shown
        // An open folder's card moves the rows after it, so each row's top comes from the layout the rows would have with no gap.
        let rest = makeLayout(excluding: dragged, gap: nil, top: listTop)
        let shelfRuns = ListLayout.runs(shown.map(\.id), kinds: shown.map(\.kind), splits: model.splits).filter { rest.rows[$0.ids[0]] != nil }
        let openRuns = ListLayout.runs(open, kinds: nil, splits: model.splits).filter { rest.rows[$0.ids[0]] != nil }
        let map = DropMap(dragged: dragged, top: listTop, width: width, shown: shown,
                          shelfRuns: shelfRuns, shelfTops: shelfRuns.map { rest.rows[$0.ids[0]]!.minY },
                          openRuns: openRuns, openTops: openRuns.map { rest.rows[$0.ids[0]]!.minY },
                          openCount: open.count, pinnedEnd: rest.dividerY + dividerHeight)
        dropMap = map
        return map
    }

    // Where a dragged row would drop, judged against where the other rows sit without it. The middle half of a folder row
    // drops into the folder, and a folder stays in the pinned section.
    private func target(at point: NSPoint, excluding dragged: String) -> DropTarget {
        let y = point.y
        // With no favorites the slot opens only once the pointer reaches the Space's name, so ordinary drags don't shift the list.
        if folderRows[dragged] == nil, bandHeight > 0 ? y - pin < bandHeight : y < listTop {
            let others = model.favorites.filter { $0.id != dragged }.count
            return .favorite(TileGrid(count: others + 1, width: width).index(at: NSPoint(x: point.x, y: y - pin)))
        }
        let step = Self.step
        let map = dropMap(excluding: dragged)
        let isFolder = { (index: Int) in if case .folder = map.shown[map.shelfRuns[index].index].kind { true } else { false } }
        if let run = ListLayout.firstRun(tops: map.shelfTops, before: y, reach: { isFolder($0) ? step * 3 / 4 : step / 2 }) {
            if isFolder(run) { return y < map.shelfTops[run] + step / 4 ? .before(map.shelfRuns[run].ids[0]) : .into(map.shelfRuns[run].ids[0]) }
            return .before(map.shelfRuns[run].ids[0])
        }
        if folderRows[dragged] != nil { return .pinnedEnd }
        // The divider belongs to the pinned side, so a Space with no pinned tab still has room to pin by a drop.
        if y < map.pinnedEnd { return .pinnedEnd }
        if let run = ListLayout.firstRun(tops: map.openTops, before: y, reach: { _ in step / 2 }) { return .open(map.openRuns[run].index) }
        return .open(map.openCount)
    }

    // A line's index counts the dragged item while it's still in place, and TabList.move counts after it leaves.
    private func place(for target: DropTarget, moving id: String) -> TabPlace? {
        switch target {
        case .open(let index):
            return .open(index)
        case .favorite(let index):
            return .favorite(index)
        case .pinnedEnd:
            return .pinned(folder: nil, index: .max)
        case .into(let folder):
            return .pinned(folder: folder, index: .max)
        case .before(let lineID):
            guard let line = model.shelf.first(where: { $0.id == lineID }) else { return nil }
            let moving = model.shelf.first { $0.id == id }
            let shift = moving.map { $0.folder == line.folder && $0.index < line.index } == true ? 1 : 0
            return .pinned(folder: line.folder, index: line.index - shift)
        }
    }

    // Rows scroll under the band, so a point on the band never names a row.
    private func rowID(at point: NSPoint) -> String? {
        covered(point) ? nil : rows.first { !$0.value.isHidden && $0.value.frame.contains(point) }?.key
    }

    private func folderID(at point: NSPoint) -> String? {
        covered(point) ? nil : folderRows.first { !$0.value.isHidden && $0.value.frame.contains(point) }?.key
    }

    private func tabID(at point: NSPoint) -> String? {
        tile(at: point)?.id ?? rowID(at: point)
    }

    // A mouse's side buttons arrive as other buttons too, so only the middle one, number 2, closes a tab.
    override func otherMouseDown(with event: NSEvent) {
        middlePress = event.buttonNumber == 2 ? tabID(at: convert(event.locationInWindow, from: nil)) : nil
        if middlePress == nil { super.otherMouseDown(with: event) }
    }

    // Chrome closes on the release over the same tab, so a press dragged off the row closes nothing.
    override func otherMouseUp(with event: NSEvent) {
        let pressed = middlePress
        middlePress = nil
        let point = convert(event.locationInWindow, from: nil)
        guard event.buttonNumber == 2, let id = pressed, tabID(at: point) == id else {
            return super.otherMouseUp(with: event)
        }
        sidebar?.actions?.closeFromList(id)
    }

    func beginRename(folder id: String) {
        guard let frame = layout.rows[id] else { return }
        reveal(id)
        if folderRows[id] == nil { makeRow(id)?.frame = frame }
        folderRows[id]?.beginRename()
    }

    // The picked rows and the shown tab's row, in sidebar order, and nothing while no row is picked.
    var selection: [String] {
        guard !picks.isEmpty else { return [] }
        return (model.pinned + model.open).map(\.id).filter { picks.contains($0) || $0 == model.active }
    }

    // Cmd+click flips one row in or out, and Shift+click takes every shown row from the anchor to this one.
    private func pick(_ id: String, range: Bool) {
        let order = (model.pinned + model.open).map(\.id)
        if range, let from = (anchor ?? model.active).flatMap(order.firstIndex(of:)), let to = order.firstIndex(of: id) {
            picks = Set(order[min(from, to)...max(from, to)]).subtracting([model.active].compactMap { $0 })
        } else if id != model.active {
            if picks.remove(id) == nil { picks.insert(id) }
            anchor = id
        }
        for (id, row) in rows { row.picked = picks.contains(id) }
    }

    func dropPicks() {
        guard !picks.isEmpty || anchor != nil else { return }
        picks = []
        anchor = nil
        for row in rows.values { row.picked = false }
    }

    // The lifted row covers the folder it's over, so it takes the folder's light too.
    private func mark(_ target: DropTarget?, dragged: String?) {
        for (id, row) in folderRows { row.target = target == .into(id) }
        guard let dragged, let row = rows[dragged] ?? folderRows[dragged] else { return }
        if case .into? = target { row.target = true } else { row.target = false }
    }

    // A row or tile acts on release, so the press shows at once and the click never feels dead.
    private func setPressed(_ view: NSView?, _ on: Bool) {
        (view as? TabRowView)?.pressed = on
        (view as? FavoriteTile)?.pressed = on
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let keys = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if keys == .command || keys == .shift, event.clickCount == 1, let id = rowID(at: point) {
            pick(id, range: keys == .shift)
            return
        }
        dropPicks()
        let covered = covered(point)
        if !covered, newTab.frame.contains(point) {
            _ = activate(newTab)
            return
        }
        if let (id, tile) = tile(at: point) {
            let spot = band.convert(point, from: self)
            press = (id, point, NSPoint(x: spot.x - tile.frame.minX, y: spot.y - tile.frame.minY))
            setPressed(tile, true)
            return
        }
        // The first click already flipped the folder, so a double-click on its name flips it back and renames it, and one elsewhere flips it again like any click.
        if let id = folderID(at: point), let row = folderRows[id] {
            if event.clickCount == 2, row.titleRect.contains(row.convert(point, from: self)) {
                sidebar?.actions?.toggleFolder(id)
                row.beginRename()
            } else {
                press = (id, point, NSPoint(x: 0, y: point.y - row.frame.minY))
                setPressed(row, true)
            }
            return
        }
        guard let id = rowID(at: point), let row = rows[id] else {
            super.mouseDown(with: event)
            if event.clickCount == 2 { sidebar?.actions?.openNewTab() }
            return
        }
        // Arc's Option+click opens a tab beside the shown one, splits the shown one with a copy, and takes a split's tab back out.
        if event.modifierFlags.contains(.option) {
            if inSplit(id) {
                sidebar?.actions?.separateTab(id)
            } else if id != model.active {
                sidebar?.actions?.splitTab(id)
            } else {
                sidebar?.actions?.splitCopy(id)
            }
            return
        }
        // The first click already selected the tab, so the second only starts the rename.
        if event.clickCount == 2 {
            row.beginRename()
            return
        }
        // The tab shows on release, so a drag onto the page still has the shown tab to split beside.
        press = (id, point, NSPoint(x: 0, y: point.y - row.frame.minY))
        setPressed(row, true)
    }

    override func mouseDragged(with event: NSEvent) {
        let tile = press.flatMap { tiles[$0.id] }
        guard let press, let row: NSView = tile ?? rows[press.id] ?? folderRows[press.id], !inSplit(press.id) else { return }
        let folder = folderRows[press.id] != nil
        let point = convert(event.locationInWindow, from: nil)
        if !dragging {
            guard max(abs(point.x - press.start.x), abs(point.y - press.start.y)) > 4 else { return }
            dragging = true
            setPressed(row, false)
            // AppKit stops sending drag events to a view that leaves the window, so raise the row without re-adding it.
            row.layer?.zPosition = 1
            // A see-through row over a folder would print both names on top of each other, so the lifted row takes the tint.
            (row as? TabRowView)?.lift = (sidebar?.superview as? ShellView)?.background
        }
        let space = sidebar?.spaceBar.dropSpace(at: event.locationInWindow).flatMap { $0 == model.space ? nil : $0 }
        if space != dropSpace {
            dropSpace = space
            sidebar?.spaceBar.mark(space)
        }
        let page = !folder && tile == nil && space == nil && point.x > bounds.maxX
        // Favorites stay out of Split View, so a tile over the page drops nowhere.
        let away = tile != nil && space == nil && point.x > bounds.maxX
        if overPage, !page { sidebar?.actions?.pageDrag(press.id, at: nil) }
        overPage = page
        if page || away || space != nil {
            if slot != nil {
                slot = nil
                mark(nil, dragged: press.id)
                gap(nil, dragged: nil)
            }
            if page { sidebar?.actions?.pageDrag(press.id, at: event.locationInWindow) }
            return
        }
        // A tile's frame counts from the band, which sits at the clip's top and not the list's.
        let spot = tile == nil ? point : band.convert(point, from: self)
        row.frame.origin = NSPoint(x: tile == nil ? row.frame.minX : spot.x - press.grab.x, y: spot.y - press.grab.y)
        let next = target(at: point, excluding: press.id)
        guard slot != next else { return }
        slot = next
        mark(next, dragged: press.id)
        gap(next, dragged: press.id)
    }

    private func gap(_ slot: DropTarget?, dragged: String?) {
        Motion.frames(name: "dropGap", duration: 0.12) { place(excluding: dragged, gap: slot, animated: $0) }
        sidebar?.placeFades()
    }

    // The model puts a dropped view in its slot at once, so its layer travels there from where the user let go.
    private func settle(_ lifted: (view: NSView, from: CGPoint)?) {
        guard let lifted, lifted.view.superview === self || lifted.view.superview === band, !lifted.view.isHidden, let layer = lifted.view.layer,
              layer.position != lifted.from else { return }
        Motion.glide([lifted], name: "dropSettle", duration: 0.15)
    }

    override func mouseUp(with event: NSEvent) {
        var lifted: (view: NSView, from: CGPoint)?
        if let id = press?.id, let row: NSView = tiles[id] ?? rows[id] ?? folderRows[id] {
            row.layer?.zPosition = 0
            (row as? TabRowView)?.lift = nil
            setPressed(row, false)
            if dragging, let layer = row.layer { lifted = (row, (layer.presentation() ?? layer).position) }
        }
        let ended = (press, dragging ? slot : nil)
        let dragged = dragging
        let dropped = overPage
        let space = dropSpace
        press = nil
        dragging = false
        dropMap = nil
        slot = nil
        overPage = false
        dropSpace = nil
        sidebar?.spaceBar.mark(nil)
        mark(nil, dragged: ended.0?.id)
        if let id = ended.0?.id {
            if folderRows[id] != nil {
                if let space {
                    sidebar?.actions?.moveFolder(id, toSpace: space)
                } else if let target = ended.1 {
                    if let place = place(for: target, moving: id) { sidebar?.actions?.move(id, to: place) }
                } else {
                    sidebar?.actions?.toggleFolder(id)
                }
            } else if let space {
                sidebar?.actions?.moveTab(id, toSpace: space)
            } else if dropped {
                sidebar?.actions?.pageDrop(id, at: event.locationInWindow)
            } else if tiles[id] != nil, dragged, ended.1 == nil {
                // A tile let go off the sidebar goes back where it was.
            } else {
                sidebar?.actions?.selectTab(id)
                if let target = ended.1, let place = place(for: target, moving: id) { sidebar?.actions?.move(id, to: place) }
            }
        }
        relayout(width: width)
        if space == nil, !dropped { settle(lifted) }
    }
}
