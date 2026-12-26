import AppKit

// The strip over Claude's page in the card: the ask when no chat shows it, the page picker, and the way back to the user's tab.
@MainActor
final class ClaudePageBar: NSView, NSMenuDelegate {
    struct Info: Equatable {
        enum Kind: String { case handoff, approval }
        var needsYou = false
        // A call waits for the page, so Hand back is the button to press.
        var waiting = false
        // The ask shows here only while no chat in the panel shows the task's run.
        var kind: Kind?
        var message: String?
        var instruction: String?
        var frame: String?
        var pause: String?
        // The user took the task over, so the page is theirs until they hand it back.
        var held = false
        // Claude ended the task, so all that's left to do here is close the page.
        var ended = false
        var address = ""
        var doing: String?
    }

    static let baseHeight: CGFloat = 40
    private static let hintFor: TimeInterval = 3
    private static let hintTitle = "Claude has this page"
    private static let hintLine = "Take over to click or type"
    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let addressFont = NSFont.systemFont(ofSize: 13)

    let dot = Dot()
    let title = NSTextField(labelWithString: "Claude's page")
    let address = NSTextField(labelWithString: "")
    let picker = MenuButton()
    let pause = DialogButton(title: "Take over", role: .plain, compact: true)
    let back = DialogButton(title: "Back to your tab", role: .plain, compact: true)
    let message = NSTextField(labelWithString: "")
    let note = NSTextField(labelWithString: "")
    let frameLine = NSTextField(labelWithString: "")
    let done = DialogButton(title: "Done", role: .primary, compact: true)
    let cancel = DialogButton(title: "Cancel", role: .plain, compact: true)
    let reject = DialogButton(title: "Reject", role: .plain, compact: true)
    private let line = NSView()
    private(set) var info = Info()
    private(set) var askShown = false
    // What the user just tried on Claude's page, while the strip answers it.
    private(set) var hinted: String?
    private var hintEnds: DispatchWorkItem?

    var onPause: (() -> Void)?
    var onBack: (() -> Void)?
    var onDone: (() -> Void)?
    var onCancel: (() -> Void)?
    var onReject: (() -> Void)?
    var onPick: ((Int) -> Void)?
    var onPickerOpen: (() -> Void)?

    // The ask row grows the strip, and the page takes the rest.
    var height: CGFloat { Self.baseHeight + askHeight }
    // The orange line takes the strip's bottom 2 pt, so the ask keeps 8 pt clear above it, the gap the top row's buttons have.
    private static let askBottom: CGFloat = 10
    private var askHeight: CGFloat { askShown ? askContent + Self.askBottom : 0 }
    private var askContent: CGFloat { max(textHeight, done.intrinsicContentSize.height) }
    private var textHeight: CGFloat { messageHeight + (note.isHidden ? 0 : 16) + (frameLine.isHidden ? 0 : 16) }
    private var messageHeight: CGFloat { 18 }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        title.font = Self.titleFont
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingTail
        address.font = Self.addressFont
        address.textColor = .secondaryLabelColor
        address.lineBreakMode = .byTruncatingTail
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        message.font = .systemFont(ofSize: 13)
        message.textColor = .labelColor
        message.lineBreakMode = .byTruncatingTail
        message.maximumNumberOfLines = 1
        for label in [note, frameLine] {
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
        }
        done.solid = .systemOrange
        pause.onClick = { [weak self] in self?.onPause?() }
        back.onClick = { [weak self] in self?.onBack?() }
        done.onClick = { [weak self] in self?.onDone?() }
        cancel.onClick = { [weak self] in self?.onCancel?() }
        reject.onClick = { [weak self] in self?.onReject?() }
        picker.isHidden = true
        picker.items.delegate = self
        dot.color = .secondaryLabelColor
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor.systemOrange.cgColor
        for view in [dot, title, address, picker, message, note, frameLine, cancel, done, reject, pause, back, line] as [NSView] { addSubview(view) }
        for view in [message, note, frameLine] as [NSView] { view.isHidden = true }
        for button in [done, cancel, reject] as [NSView] { button.isHidden = true }
        line.isHidden = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func show(_ next: Info) {
        let changed = next != info
        info = next
        // A chat in the panel shows its own Needs you card, so the strip keeps to the page and the way back.
        let ask = next.message != nil
        askShown = ask
        dot.color = next.needsYou ? .systemOrange : .secondaryLabelColor
        line.isHidden = !next.needsYou
        picker.isHidden = picker.items.numberOfItems < 2
        let press = next.pause ?? "Take over"
        if pause.title != press || pause.toolTip == nil {
            pause.title = press
            pause.toolTip = MenuCommands.tip(press, next.ended ? #selector(AppController.closeActiveTab(_:)) : #selector(AppController.toggleLend(_:)))
        }
        pause.solid = next.waiting ? .systemOrange : nil
        pause.isHidden = next.pause == nil || ask
        back.isHidden = next.ended
        if next.held || next.ended || next.needsYou { endHint() }
        paint()
        message.stringValue = next.message ?? ""
        message.toolTip = next.message
        message.isHidden = !ask
        note.stringValue = next.instruction ?? ""
        note.toolTip = next.instruction
        note.isHidden = next.instruction == nil
        frameLine.stringValue = next.frame ?? ""
        frameLine.toolTip = next.frame
        frameLine.isHidden = next.frame == nil
        let handoff = next.kind == .handoff
        done.isHidden = !(ask && handoff)
        cancel.isHidden = !(ask && handoff)
        reject.isHidden = !(ask && next.kind == .approval)
        if changed { needsLayout = true }
        needsDisplay = true
    }

    private var doing: String? { hinted == nil && !info.held ? info.doing : nil }

    // The hint takes the title's and the address's own places and lights the button in its place, so nothing in the strip moves.
    private func paint() {
        let hints = hinted != nil
        title.stringValue = hints ? Self.hintTitle : info.ended ? "Claude is done" : info.held ? "You have this page" : doing ?? "Claude's page"
        title.toolTip = doing
        address.stringValue = hints ? Self.hintLine : info.address
        address.toolTip = hints || info.address.isEmpty ? nil : info.address
        let role: DialogPanel.Role = hints || info.held || info.ended ? .primary : .plain
        if pause.role != role { pause.role = role }
    }

    // Answers whether this is a new try, so a run of clicks speaks and logs once.
    func hint(_ what: String) -> Bool {
        let new = hinted != what
        let first = hinted == nil
        hinted = what
        hintEnds?.cancel()
        let ends = DispatchWorkItem { [weak self] in self?.endHint() }
        hintEnds = ends
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hintFor, execute: ends)
        guard first else { return new }
        paint()
        needsLayout = true
        if let window {
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                .announcement: "\(Self.hintTitle). \(Self.hintLine).", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        return new
    }

    func endHint() {
        hintEnds?.cancel()
        hintEnds = nil
        guard hinted != nil else { return }
        hinted = nil
        paint()
        needsLayout = true
    }

    func showPages(_ titles: [String], shown: Int?) {
        picker.isHidden = titles.count < 2
        let menu = picker.items
        menu.removeAllItems()
        picker.title = shown.map { "Page \($0 + 1) of \(titles.count)" } ?? "\(titles.count) Pages"
        for (index, title) in titles.enumerated() {
            let item = NSMenuItem(title: title, action: #selector(picked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = index == shown ? .on : .off
            menu.addItem(item)
        }
        needsLayout = true
    }

    func menuNeedsUpdate(_ menu: NSMenu) { onPickerOpen?() }

    // A window's own background isn't part of its content view, and AppKit can hand over a dirty rect as big as the window.
    override func draw(_ dirtyRect: NSRect) {
        (NSColor.windowBackgroundColor.blended(withFraction: 0.06, of: .labelColor) ?? .windowBackgroundColor).setFill()
        bounds.fill()
    }

    var titleCut: Bool { title.frame.width < ceil(title.cell?.cellSize.width ?? 0) }

    override func layout() {
        super.layout()
        dot.frame = NSRect(x: 16, y: (Self.baseHeight - 8) / 2, width: 8, height: 8)
        let backSize = back.intrinsicContentSize
        back.frame = NSRect(x: bounds.width - 12 - backSize.width, y: (Self.baseHeight - backSize.height) / 2,
                            width: backSize.width, height: backSize.height)
        var right = back.isHidden ? bounds.width - 12 : back.frame.minX - 8
        if !pause.isHidden {
            let size = pause.intrinsicContentSize
            pause.frame = NSRect(x: right - size.width, y: (Self.baseHeight - size.height) / 2, width: size.width, height: size.height)
            right = pause.frame.minX - 8
        }
        if !picker.isHidden {
            let size = picker.intrinsicContentSize
            picker.frame = NSRect(x: right - size.width, y: (Self.baseHeight - size.height) / 2, width: size.width, height: size.height)
            right = picker.frame.minX - 8
        }
        let titleHeight = title.intrinsicContentSize.height
        let titleWidth = ceil(title.cell?.cellSize.width ?? title.intrinsicContentSize.width)
        let titleX = dot.frame.maxX + 8
        // Claude's line can run long, so it takes at most half the room and the address keeps the rest.
        let titleRoom = doing == nil ? titleWidth : min(titleWidth, max(0, (right - titleX) / 2))
        title.frame = NSRect(x: titleX, y: (Self.baseHeight - titleHeight) / 2, width: titleRoom, height: titleHeight)
        let addressHeight = address.intrinsicContentSize.height
        // The cell draws its text 2 pt in, so the address ends 2 pt before the button to keep its text at the edge.
        address.frame = NSRect(x: title.frame.maxX + 10, y: (Self.baseHeight - addressHeight) / 2,
                               width: max(0, right - 2 - title.frame.maxX - 10), height: addressHeight)
        line.frame = NSRect(x: 0, y: height - 2, width: bounds.width, height: 2)
        line.layer?.backgroundColor = NSColor.systemOrange.cgColor
        guard askShown else { return }
        let row = Self.baseHeight
        var buttonRight = bounds.width - 12
        for button in [done, cancel, reject] as [DialogButton] where !button.isHidden {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: buttonRight - size.width, y: row + (askContent - size.height) / 2, width: size.width, height: size.height)
            buttonRight = button.frame.minX - 6
        }
        let room = max(0, buttonRight - 16)
        var lineTop = row + (askContent - textHeight) / 2
        message.frame = NSRect(x: 16, y: lineTop, width: room, height: messageHeight)
        lineTop += messageHeight
        if !note.isHidden {
            note.frame = NSRect(x: 16, y: lineTop, width: room, height: 16)
            lineTop += 16
        }
        if !frameLine.isHidden {
            frameLine.frame = NSRect(x: 16, y: lineTop, width: room, height: 16)
        }
    }

    @objc private func picked(_ item: NSMenuItem) { onPick?(item.tag) }
}

// The card's Claude page sits under the strip, which grows a row while it carries the ask.
@MainActor
final class ClaudePageView: NSView {
    let bar = ClaudePageBar()
    let pageArea = NSView()
    var onTry: ((String) -> Void)?
    var onEnter: (() -> Void)?
    var rowMenu: (() -> NSMenu?)?
    lazy var shield = Later<ClaudeShield>({ ClaudeShield(frame: .zero) }, placed: { [weak self] made in
        guard let self else { return }
        made.frame = pageArea.bounds
        made.onTry = { [weak self] what in self?.onTry?(what) }
        made.onEnter = { [weak self] in self?.onEnter?() }
        made.rowMenu = { [weak self] in self?.rowMenu?() }
    })
    var cover: ClaudeCover { shield.made?.cover ?? .none }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(pageArea)
        addSubview(bar)
        pageArea.addSubview(shield.slot)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let height = bar.height
        bar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        pageArea.frame = NSRect(x: 0, y: height, width: bounds.width, height: max(0, bounds.height - height))
    }
}
