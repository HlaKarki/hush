import AppKit
import HushCore

// The Claude section above the Space bar: the tasks that need the user, the one whose page the card shows, and the ones outside agents run.
@MainActor
final class ClaudeRowsView: NSView {
    private static let headerHeight: CGFloat = 18
    private static let gap: CGFloat = 4
    private static let step = ListLayout.rowHeight + ListLayout.rowGap
    let header = NSTextField(labelWithString: "Claude")
    private(set) var rows: [String: TabRowView] = [:]
    private(set) var dots: [String: Dot] = [:]
    private(set) var spinners: [String: StatusIcon] = [:]
    private(set) var items: [SidebarClaudeRow] = []
    private(set) weak var lit: TabRowView?
    private var press: TabRowView?
    private var pointerAt: NSPoint?
    var onPick: ((String) -> Void)?
    var onEnd: ((String) -> Void)?
    var menuFor: ((String) -> NSMenu?)?

    var height: CGFloat {
        guard !items.isEmpty else { return 0 }
        return Self.headerHeight + Self.gap + CGFloat(items.count) * Self.step - ListLayout.rowGap + Self.gap
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .secondaryLabelColor
        addSubview(header)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(_ next: [SidebarClaudeRow]) {
        let ids = Set(next.map(\.task))
        for (id, row) in rows where !ids.contains(id) {
            if row === lit { lit = nil }
            row.removeFromSuperview()
            rows[id] = nil
            dots.removeValue(forKey: id)?.removeFromSuperview()
            spinners.removeValue(forKey: id)?.removeFromSuperview()
        }
        for item in next {
            let row = rows[item.task] ?? {
                let made = TabRowView(id: item.task, closable: true)
                made.closeCoversDetail = true
                made.onPress = { [weak self] in
                    guard let self else { return false }
                    onPick?(item.task)
                    return true
                }
                // The next row slides under the pointer when one ends, so a double-click's second press mustn't end that one too.
                made.onClose = { [weak self, weak made] in
                    if (made?.closeButton.clicks ?? 1) < 2 { self?.onEnd?(item.task) }
                }
                made.menuProvider = { [weak self] in self?.menuFor?(item.task) }
                addSubview(made)
                rows[item.task] = made
                let dot = Dot()
                dot.color = .systemOrange
                addSubview(dot)
                dots[item.task] = dot
                let spinner = StatusIcon()
                spinner.image = NSImage(systemSymbolName: "progress.indicator", accessibilityDescription: "Working")?
                    .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
                spinner.contentTintColor = .secondaryLabelColor
                addSubview(spinner)
                spinners[item.task] = spinner
                return made
            }()
            let (tip, said): (String?, String?) = item.waiting ? ("Claude is waiting for you", "Claude is waiting for you")
                : item.done ? ("Claude is done", "done")
                : item.yours ? ("You have this page. Hand it back when you're done.", "you have this page") : (nil, nil)
            row.set(title: item.title, icon: NSImage(systemSymbolName: "bubble.left", accessibilityDescription: nil), selected: item.shown)
            row.setDetail(item.done ? "Done" : item.yours && !item.waiting ? "Yours" : nil, tip: tip)
            row.setDoing(item.doing, marked: false)
            row.setClose(item.done ? "Close" : "End Task", always: false)
            row.spoken = said.map { "\(item.title), \($0)" }
            dots[item.task]?.color = item.needsYou ? .systemOrange : nil
            spinners[item.task]?.spins = item.working
        }
        let wasHidden = isHidden
        let had = items.count
        items = next
        isHidden = next.isEmpty
        showMarks()
        needsLayout = true
        if wasHidden != isHidden || had != next.count { superview?.needsLayout = true }
    }

    override func layout() {
        super.layout()
        header.frame = NSRect(x: 4, y: 0, width: bounds.width - 8, height: Self.headerHeight)
        var y = Self.headerHeight + Self.gap
        for item in items {
            guard let row = rows[item.task] else { continue }
            row.frame = NSRect(x: 0, y: y, width: bounds.width, height: ListLayout.rowHeight)
            let dot = dots[item.task]
            dot?.frame = NSRect(x: bounds.width - 10, y: y + (ListLayout.rowHeight - 6) / 2, width: 6, height: 6)
            spinners[item.task]?.frame = NSRect(x: bounds.width - 24, y: y + (ListLayout.rowHeight - 14) / 2, width: 14, height: 14)
            y += Self.step
        }
        // Rows move under a still pointer when one ends, and no mouse event comes to say so.
        light()
    }

    // The X takes the mark's place under the pointer, so a row never shows both.
    private func showMarks() {
        for item in items {
            let covered = rows[item.task].map { $0 === lit } ?? false
            dots[item.task]?.isHidden = covered
            spinners[item.task]?.isHidden = !item.working || covered
        }
    }

    // The rows are the only thing here, so a point on one names the task under the pointer.
    private func row(at inWindow: NSPoint) -> TabRowView? {
        let point = convert(inWindow, from: nil)
        guard !isHiddenOrHasHiddenAncestor, visibleRect.contains(point) else { return nil }
        return rows.values.first { $0.frame.contains(point) }
    }

    override func mouseEntered(with event: NSEvent) { pointer(event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { pointer(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { pointer(nil) }

    func pointer(_ inWindow: NSPoint?) {
        pointerAt = inWindow
        light()
    }

    private func light() {
        let row = pointerAt.flatMap(row)
        guard row !== lit else { return }
        lit?.hovering = false
        row?.hovering = true
        lit = row
        showMarks()
    }

    // A click acts on release, so a press that leaves the row never picks it.
    override func mouseDown(with event: NSEvent) {
        guard let row = row(at: event.locationInWindow) else { return }
        press = row
        row.pressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let row = press else { return }
        row.pressed = row.frame.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard let row = press else { return }
        press = nil
        let inside = row.frame.contains(convert(event.locationInWindow, from: nil))
        row.pressed = false
        guard inside else { return }
        onPick?(row.id)
    }
}
