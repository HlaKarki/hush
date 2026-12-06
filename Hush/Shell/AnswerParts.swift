import AppKit

// A code panel's top strip names the fence's language and copies the code as written.
@MainActor
final class CodeBar: NSView {
    static let height: CGFloat = 24
    let label = NSTextField(labelWithString: "")
    let copy = FirstClickButton(title: "Copy", target: nil, action: nil)
    private(set) var code = ""
    private(set) var language: String?
    private(set) var range = NSRange(location: NSNotFound, length: 0)
    private var copies = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabelColor
        copy.isBordered = false
        copy.hoverFill = true
        copy.font = .systemFont(ofSize: 11)
        copy.contentTintColor = .secondaryLabelColor
        copy.imagePosition = .imageLeading
        copy.target = self
        copy.action = #selector(copyPressed)
        addSubview(label)
        addSubview(copy)
        showTitle(copied: false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func show(code: String, language: String?, range: NSRange) {
        guard code != self.code || language != self.language || range != self.range else { return }
        self.code = code
        self.language = language
        self.range = range
        label.stringValue = language ?? ""
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let size = copy.intrinsicContentSize
        // The hover fill needs room around the text, so the frame grows while the text stays put.
        copy.frame = NSRect(x: bounds.width - 14 - ceil(size.width), y: (bounds.height - size.height) / 2 - 2, width: ceil(size.width) + 12,
                            height: size.height + 4)
        let height = label.intrinsicContentSize.height
        // The cell draws its text 2 pt in, so the label starts 2 pt early to line up with the code under it.
        label.frame = NSRect(x: 8, y: (bounds.height - height) / 2, width: max(0, copy.frame.minX - 10), height: height)
    }

    private func showTitle(copied: Bool) {
        copy.title = copied ? "Copied" : "Copy"
        copy.image = NSImage(systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: copy.title)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .regular))
        needsLayout = true
    }

    @objc private func copyPressed() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        copies += 1
        let mark = copies
        showTitle(copied: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, copies == mark else { return }
            showTitle(copied: false)
        }
    }
}

// A symbol's own alignment insets stretch the frame past its height constraint, and the hover fill with it.
final class SquareButton: FirstClickButton {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
}

@MainActor
final class AnswerHeader: NSView {
    static let height: CGFloat = 44
    let titleButton = TitleButton()
    let newChat = SquareButton()
    let close = SquareButton()
    private let stack = NSStackView()
    private(set) var state = ""
    var onHistory: (() -> Void)?
    var onNewChat: (() -> Void)?
    var onClose: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        titleButton.target = self
        titleButton.action = #selector(historyPressed)
        for (button, symbol, tip, action) in [(newChat, "square.and.pencil", "New Chat", #selector(newChatPressed)),
                                              (close, "xmark", "Close", #selector(closePressed))] {
            button.bare(symbol, tip, point: 11, weight: .semibold)
            button.target = self
            button.action = action
        }
        // The X does what ⌘E does while the panel is open, so it shows that key.
        close.toolTip = MenuCommands.tip("Close", #selector(AppController.toggleAskPanel(_:)))
        stack.spacing = 8
        stack.addView(titleButton, in: .leading)
        for view in [newChat, close] as [NSView] { stack.addView(view, in: .trailing) }
        stack.setCustomSpacing(2, after: newChat)
        // The title button brings 8 pt of its own padding for the hover fill, so its fill starts at 16 and its text at 24.
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            titleButton.heightAnchor.constraint(equalToConstant: 24),
            newChat.widthAnchor.constraint(equalToConstant: 24),
            newChat.heightAnchor.constraint(equalToConstant: 24),
            close.widthAnchor.constraint(equalToConstant: 24),
            close.heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func show(status state: SidebarAgent.Status, title name: String, waiting: Int) {
        titleButton.waiting = waiting
        self.state = state.label
        newChat.isHidden = false
        titleButton.text = name
        needsLayout = true
    }

    // A tab with no chat has nothing to copy, retry or leave, so the header names the new chat.
    func showEmpty(waiting: Int) {
        titleButton.waiting = waiting
        state = "New chat"
        titleButton.text = "New chat"
        newChat.isHidden = true
        needsLayout = true
    }

    @objc private func closePressed() { onClose?() }
    @objc private func historyPressed() { onHistory?() }
    @objc private func newChatPressed() { onNewChat?() }
}

// The chat's name opens the title's history, so it carries a small chevron and the waiting dot of a chat that needs the user.
final class TitleButton: FirstClickButton {
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let gap: CGFloat = 6
    private static let chevron: CGFloat = 9
    private static let dot: CGFloat = 6
    private static let pad: CGFloat = 8
    var text = "" {
        didSet {
            guard text != oldValue else { return }
            toolTip = text
            setAccessibilityLabel(text)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var waiting = 0 {
        didSet {
            guard waiting != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        hoverFill = true
        setAccessibilityRole(.button)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var textWidth: CGFloat { ceil((text as NSString).size(withAttributes: [.font: Self.font]).width) }
    private var tail: CGFloat { Self.gap + Self.chevron + (waiting > 0 ? 4 + Self.dot : 0) }

    override var intrinsicContentSize: NSSize { NSSize(width: 2 * Self.pad + textWidth + tail, height: 24) }

    // The drawn title's own box, which starts at the panel's content edge under the button's hover fill.
    var textFrame: NSRect { NSRect(x: Self.pad, y: 0, width: max(0, bounds.width - 2 * Self.pad - tail), height: bounds.height) }

    // A title with no room ends in an ellipsis, so the chevron and the dot always keep their place.
    private func fitted(_ room: CGFloat) -> String {
        guard textWidth > room else { return text }
        var cut = text
        while !cut.isEmpty, (cut as NSString).size(withAttributes: [.font: Self.font]).width + 6 > room { cut.removeLast() }
        return cut + "…"
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let room = max(0, bounds.width - 2 * Self.pad - tail)
        let shown = fitted(room)
        let height = ceil((shown as NSString).size(withAttributes: [.font: Self.font]).height)
        (shown as NSString).draw(at: NSPoint(x: Self.pad, y: (bounds.height - height) / 2), withAttributes: [
            .font: Self.font, .foregroundColor: NSColor.labelColor,
        ])
        let x = bounds.width - Self.pad - (waiting > 0 ? 4 + Self.dot : 0) - Self.chevron
        let mid = bounds.midY
        let chevron = NSBezierPath()
        chevron.move(to: NSPoint(x: x + 1.5, y: mid - 2))
        chevron.line(to: NSPoint(x: x + Self.chevron / 2, y: mid + 2))
        chevron.line(to: NSPoint(x: x + Self.chevron - 1.5, y: mid - 2))
        chevron.lineWidth = 1.4
        chevron.lineCapStyle = .round
        chevron.lineJoinStyle = .round
        NSColor.secondaryLabelColor.setStroke()
        chevron.stroke()
        guard waiting > 0 else { return }
        NSColor.systemOrange.setFill()
        NSBezierPath(ovalIn: NSRect(x: bounds.width - Self.pad - Self.dot, y: mid - Self.dot / 2, width: Self.dot, height: Self.dot)).fill()
    }
}

// The panel on a tab with no chat says what a first question reads, just above the composer.
@MainActor
final class EmptyAsk: NSView {
    let heading = NSTextField(labelWithString: AnswerCard.emptyText)
    let line = NSTextField(labelWithString: AnswerCard.pageLine)

    override init(frame: NSRect) {
        super.init(frame: frame)
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        heading.textColor = .labelColor
        line.font = .systemFont(ofSize: 13)
        line.textColor = .secondaryLabelColor
        for label in [heading, line] {
            label.alignment = .left
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 0
            addSubview(label)
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    // A first question with several chips reads them all, so the line says so and the chips name the tabs.
    // A panel with no page has nothing to say about a page, so it names Claude and drops the line.
    func show(tabs: Int, page: Bool) {
        let several = tabs > 1
        heading.stringValue = several ? AnswerCard.tabsText : page ? AnswerCard.emptyText : AnswerCard.askText
        line.stringValue = several ? AnswerCard.tabsLine : AnswerCard.pageLine
        line.isHidden = !several && !page
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = max(0, bounds.width - 48)
        let shown = [heading, line].filter { !$0.isHidden }
        let heights = shown.map { label -> CGFloat in
            label.preferredMaxLayoutWidth = width
            return ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height
                        ?? label.intrinsicContentSize.height)
        }
        let gap: CGFloat = 4
        var y = max(0, bounds.height - 12 - heights.reduce(0, +) - gap * CGFloat(max(0, shown.count - 1)))
        for (label, height) in zip(shown, heights) {
            label.frame = NSRect(x: 24, y: y, width: width, height: height)
            y += height + gap
        }
    }
}

// A bubble sits inside a wide left margin, so it fills a rounded rect inside its margins instead of the whole line.
final class QuestionBlock: NSTextBlock {
    override func drawBackground(withFrame frameRect: NSRect, in controlView: NSView?, characterRange charRange: NSRange,
                                 layoutManager: NSLayoutManager) {
        let left = width(for: .margin, edge: .minX), top = width(for: .margin, edge: .minY)
        let rect = NSRect(x: frameRect.minX + left, y: frameRect.minY + top,
                          width: frameRect.width - left - width(for: .margin, edge: .maxX),
                          height: frameRect.height - top - width(for: .margin, edge: .maxY))
        backgroundColor?.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
    }
}

// AppKit fills a text block's background over its margins too, so a panel fills only the rect inside them.
final class PanelBlock: NSTextBlock {
    override func drawBackground(withFrame frameRect: NSRect, in controlView: NSView?, characterRange charRange: NSRange,
                                 layoutManager: NSLayoutManager) {
        var rect = frameRect
        let top = width(for: .margin, edge: .minY)
        rect.origin.y += top
        rect.size.height -= top + width(for: .margin, edge: .maxY)
        backgroundColor?.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
    }
}

@MainActor
final class JumpButton: NSButton, PanelTinted {
    static let size: CGFloat = 28

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        isBordered = false
        title = ""
        image = NSImage(systemSymbolName: "arrow.down", accessibilityDescription: "Scroll to the end")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        imagePosition = .imageOnly
        contentTintColor = .secondaryLabelColor
        toolTip = "Scroll to the end"
        refusesFirstResponder = true
        wantsLayer = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        // The disc hides the text under it, so it takes the panel's wash without the glass's see-through.
        CommandPanel.washColor(CommandPanel.enclosing(self)?.spaceTint).withAlphaComponent(1).setFill()
        shape.fill()
        NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.16 : 0.07).setFill()
        shape.fill()
        NSColor.labelColor.withAlphaComponent(0.15).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        super.draw(dirtyRect)
    }
}

// The ask that waits on the user in the thread, under the running turn's work line.
struct NeedsYou: Equatable {
    enum Kind: String { case handoff, approval }
    let kind: Kind
    let text: String
    let frame: String?
    let showPage: Bool
}

@MainActor
final class NeedsYouCard: NSView {
    private static let pad: CGFloat = 12
    private static let bodyFont = NSFont.systemFont(ofSize: 13)
    static let approvalHint = "Click the outlined control on Claude's page to do it."

    private let dot = Dot()
    private let header = NSTextField(labelWithString: "")
    private let body = NSTextField(wrappingLabelWithString: "")
    private let frameLine = NSTextField(wrappingLabelWithString: "")
    private let instruction = NSTextField(wrappingLabelWithString: "")
    let showPage = FirstClickButton(title: "Show page", target: nil, action: nil)
    let cancel = DialogButton(title: "Cancel", role: .plain, compact: true)
    let done = DialogButton(title: "Done", role: .primary, compact: true)
    let reject = DialogButton(title: "Reject", role: .plain, compact: true)
    private(set) var need: NeedsYou?
    var title: String { header.stringValue }
    var instructionText: String { instruction.stringValue }
    var showsInstruction: Bool { !instruction.isHidden }

    var onDone: (() -> Void)?
    var onCancel: (() -> Void)?
    var onShowPage: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        dot.color = .systemOrange
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .systemOrange
        body.font = Self.bodyFont
        body.textColor = .labelColor
        body.lineBreakMode = .byWordWrapping
        body.maximumNumberOfLines = 0
        frameLine.font = .systemFont(ofSize: 11)
        frameLine.textColor = .secondaryLabelColor
        frameLine.lineBreakMode = .byWordWrapping
        frameLine.maximumNumberOfLines = 0
        instruction.font = .systemFont(ofSize: 12)
        instruction.textColor = .secondaryLabelColor
        instruction.lineBreakMode = .byWordWrapping
        instruction.maximumNumberOfLines = 0
        showPage.isBordered = false
        showPage.hoverFill = true
        showPage.contentTintColor = .secondaryLabelColor
        showPage.font = .systemFont(ofSize: 11)
        showPage.target = self
        showPage.action = #selector(showPressed)
        done.solid = .systemOrange
        done.onClick = { [weak self] in self?.onDone?() }
        cancel.onClick = { [weak self] in self?.onCancel?() }
        reject.onClick = { [weak self] in self?.onCancel?() }
        for view in [dot, header, body, frameLine, instruction, showPage, cancel, done, reject] as [NSView] { addSubview(view) }
        for button in [cancel, done, reject] as [NSView] { button.isHidden = true }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    static func height(_ need: NeedsYou, width: CGFloat) -> CGFloat {
        let inner = max(0, width - 2 * pad)
        let body = measure(need.text, font: bodyFont, width: inner)
        let frame = need.frame.map { measure($0, font: .systemFont(ofSize: 11), width: inner) + 4 } ?? 0
        let hint = need.kind == .approval ? measure(NeedsYouCard.approvalHint, font: .systemFont(ofSize: 12), width: inner) + 4 : 0
        return pad + 14 + 6 + body + frame + hint + 10 + 24 + pad
    }

    private static func measure(_ text: String, font: NSFont, width: CGFloat) -> CGFloat {
        ceil((text as NSString).boundingRect(with: NSSize(width: max(1, width), height: .greatestFiniteMagnitude),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height)
    }

    func show(_ need: NeedsYou) {
        self.need = need
        let handoff = need.kind == .handoff
        header.stringValue = handoff ? "Needs you" : "Your OK"
        body.stringValue = need.text
        frameLine.stringValue = need.frame ?? ""
        frameLine.isHidden = need.frame == nil
        instruction.stringValue = handoff ? "" : Self.approvalHint
        instruction.isHidden = handoff
        showPage.isHidden = !need.showPage
        done.isHidden = !handoff
        cancel.isHidden = !handoff
        reject.isHidden = handoff
        needsLayout = true
    }

    @objc private func showPressed() { onShowPage?() }

    override func layout() {
        super.layout()
        let width = max(0, bounds.width - 2 * Self.pad)
        var y = Self.pad
        dot.frame = NSRect(x: Self.pad, y: y + (14 - 6) / 2, width: 6, height: 6)
        header.frame = NSRect(x: Self.pad + 6 + 6, y: y, width: max(0, width - 12), height: 14)
        y += 14 + 6
        let bodyHeight = Self.measure(body.stringValue, font: Self.bodyFont, width: width)
        body.preferredMaxLayoutWidth = width
        body.frame = NSRect(x: Self.pad, y: y, width: width, height: bodyHeight)
        y += bodyHeight
        if !frameLine.isHidden {
            let height = Self.measure(frameLine.stringValue, font: frameLine.font ?? .systemFont(ofSize: 11), width: width)
            frameLine.preferredMaxLayoutWidth = width
            frameLine.frame = NSRect(x: Self.pad, y: y + 4, width: width, height: height)
            y += height + 4
        }
        if !instruction.isHidden {
            let height = Self.measure(instruction.stringValue, font: instruction.font ?? .systemFont(ofSize: 12), width: width)
            instruction.preferredMaxLayoutWidth = width
            instruction.frame = NSRect(x: Self.pad, y: y + 4, width: width, height: height)
        }
        let row = bounds.height - Self.pad - 24
        var right = bounds.width - Self.pad
        for button in [done, cancel, reject] as [DialogButton] where !button.isHidden {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: right - size.width, y: row + (24 - size.height) / 2, width: size.width, height: size.height)
            right = button.frame.minX - 6
        }
        if !showPage.isHidden {
            let size = showPage.intrinsicContentSize
            showPage.frame = NSRect(x: Self.pad - 4, y: row + (24 - size.height) / 2, width: size.width, height: size.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        shape.fill()
        NSColor.systemOrange.withAlphaComponent(0.45).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
}
