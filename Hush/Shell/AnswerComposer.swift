import AppKit
import HushCore

// The card sizes the field's row from its text, so a text set in code lays the card out again.
final class AskField: NSTextField {
    var onText: (() -> Void)?

    override var stringValue: String {
        didSet { onText?() }
    }
}

final class ComposerCard: NSView {
    static let inset: CGFloat = 10
    // The card sits 10 pt in from the panel, so a 14 pt pad puts the chips and the text at 24.
    static let pad: CGFloat = 14
    static let gap: CGFloat = 4
    static let toolbar: CGFloat = 30

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        shape.fill()
        NSColor.labelColor.withAlphaComponent(0.1).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
}

@MainActor
final class SendButton: HoverView {
    static let size: CGFloat = 28
    private(set) var stopping = false
    private(set) var armed = false
    var onSend: (() -> Void)?
    var onStop: (() -> Void)?
    var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        toolTip = "Send ↩"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Send")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func show(stopping: Bool, armed: Bool) {
        self.stopping = stopping
        self.armed = armed
        alphaValue = stopping || armed ? 1 : 0.35
        toolTip = stopping ? "Stop" : "Send ↩"
        setAccessibilityLabel(stopping ? "Stop" : "Send")
        needsDisplay = true
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseDragged(with event: NSEvent) { pressed = bounds.contains(convert(event.locationInWindow, from: nil)) }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        guard inside else { return }
        if stopping { onStop?() } else if armed { onSend?() }
    }

    override func accessibilityPerformPress() -> Bool {
        guard stopping || armed else { return false }
        if stopping { onStop?() } else { onSend?() }
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        NSColor.labelColor.withAlphaComponent(pressed ? 0.85 : 1).setFill()
        shape.fill()
        let mid = bounds.midX
        if stopping {
            let square = NSRect(x: mid - 4, y: bounds.midY - 4, width: 8, height: 8)
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(roundedRect: square, xRadius: 2, yRadius: 2).fill()
            return
        }
        // The arrow is drawn rather than pictured, so a capture shows it in the card's own color.
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: mid, y: 19))
        arrow.line(to: NSPoint(x: mid, y: 8.5))
        arrow.move(to: NSPoint(x: mid - 4, y: 13.5))
        arrow.line(to: NSPoint(x: mid, y: 8.5))
        arrow.line(to: NSPoint(x: mid + 4, y: 13.5))
        arrow.lineWidth = 1.8
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        NSColor.windowBackgroundColor.setStroke()
        arrow.stroke()
    }
}

extension AnswerCard {
    // A pick changes the run's next turns, and the account's model shows until the user picks one.
    func showModels(pick: String?, effort: String?, open: Bool) {
        modelMenu.isHidden = !open
        let choices = ClaudeModel.choices(account: account)
        let current = pick ?? account
        let picked = choices.first { $0.model == current } ?? choices[0]
        if choices != self.choices || effort != self.effort || picked.model != pickedModel {
            self.choices = choices
            self.effort = effort
            pickedModel = picked.model
            let items = modelMenu.items
            items.removeAllItems()
            for choice in choices {
                let item = ClosureItem(choice.title) { [weak self] in self?.pickModel(choice.model) }
                item.state = choice.model == picked.model ? .on : .off
                items.addItem(item)
            }
            items.addItem(.separator())
            // The levels sit in a submenu, so a model named Default never shares a title with the effort named Default.
            let levels = NSMenu()
            for level in [String?.none] + ClaudeModel.efforts.map(Optional.some) {
                let item = ClosureItem(level.map(ClaudeModel.effortLabel) ?? "Default") { [weak self] in self?.pickEffort(level) }
                item.state = level == effort ? .on : .off
                levels.addItem(item)
            }
            let efforts = NSMenuItem(title: "Effort", action: nil, keyEquivalent: "")
            efforts.submenu = levels
            items.addItem(efforts)
        }
        modelMenu.title = picked.title
        modelMenu.detail = effort.map(ClaudeModel.effortLabel)
    }

    func pickModel(_ model: String?) {
        onPickModel?(model)
        if canSend { window?.makeFirstResponder(field) }
    }

    func pickEffort(_ level: String?) {
        onPickEffort?(level)
        if canSend { window?.makeFirstResponder(field) }
    }

    func showSend() {
        let typed = !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        send.show(stopping: running, armed: canSend && typed)
    }

    func sendTyped() {
        let typed = field.stringValue
        guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        field.stringValue = ""
        recall = nil
        onSend?(typed)
    }

    @objc func addTab() { onAddTab?() }

    // The field grows with its lines up to six, and past that its editor scrolls to the caret.
    func fieldHeight(width: CGFloat) -> CGFloat {
        guard let cell = field.cell, width > 0 else { return Self.fieldLines.one }
        _ = field.stringValue
        // A chat that can't continue shows its reason in the placeholder, so the reason's own lines count toward the card's height.
        let measured: CGFloat
        if field.stringValue.isEmpty, let placeholder = field.placeholderString, !placeholder.isEmpty {
            measured = (placeholder as NSString).boundingRect(with: NSSize(width: width - 4, height: 10_000),
                                                             options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                             attributes: [.font: Self.fieldFont]).height
        } else {
            measured = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height
        }
        return min(max(ceil(measured), Self.fieldLines.one), Self.fieldLines.six)
    }

    func controlTextDidChange(_ obj: Notification) {
        recall = nil
        needsLayout = true
        showSend()
        onDraft?()
    }

    // Up past the first line moves the caret as AppKit does, so only a caret on the first line walks the questions.
    func caretOnFirstLine(_ view: NSTextView) -> Bool {
        let length = (view.string as NSString).length
        guard length > 0, let manager = view.layoutManager else { return true }
        var glyphs = NSRange()
        manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &glyphs)
        let end = NSMaxRange(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
        let at = view.selectedRange().location
        return at < end || (at == length && end == length && !view.string.hasSuffix("\n"))
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            // AppKit sends this for Shift+Return too, so the keys held decide between a new line and a send.
            if (window as? HushWindow)?.keyDownFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            sendTyped()
        case #selector(NSResponder.cancelOperation(_:)):
            onLeave?()
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            let up = selector == #selector(NSResponder.moveUp(_:))
            guard canSend, recall != nil || (up && caretOnFirstLine(textView)),
                  let step = QuestionRecall.step(transcript.map(\.question), typed: field.stringValue, recall: recall, up: up)
            else { return false }
            field.stringValue = step.text
            recall = step.recall
            textView.setSelectedRange(NSRange(location: (step.text as NSString).length, length: 0))
        default:
            return false
        }
        return true
    }
}
