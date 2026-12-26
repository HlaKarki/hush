import AppKit
import HushCore

// How much of Claude's page its shield takes: everything while only Claude may touch it, the keys alone once the page is the
// user's but their keyboard hasn't gone in, and nothing after that.
enum ClaudeCover { case all, keys, none }

// The few seconds a bar answers a click or a key on a page that Claude has.
@MainActor
final class ClaudeHint {
    static let line = "Take over to click or type"
    private static let lasts: TimeInterval = 3
    // What the user just tried, while the hint shows.
    private(set) var tried: String?
    private var ends: DispatchWorkItem?
    var onChange: ((_ shown: Bool) -> Void)?

    // Answers whether this is a new try, so a run of clicks speaks and logs once.
    func show(_ what: String) -> Bool {
        let was = tried
        tried = what
        ends?.cancel()
        let ends = DispatchWorkItem { [weak self] in self?.end() }
        self.ends = ends
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lasts, execute: ends)
        if was == nil { onChange?(true) }
        return was != what
    }

    func end() {
        ends?.cancel()
        ends = nil
        guard tried != nil else { return }
        tried = nil
        onChange?(false)
    }
}

extension NSView {
    // For words that change on screen while VoiceOver is somewhere else. It runs a line into the next one unless the line ends.
    func speak(_ lines: [String]) -> String {
        let words = lines.map { line in line.last.map(".!?".contains) == false ? line + "." : line }.joined(separator: " ")
        if let window {
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                .announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        return words
    }
}

// Lies over a page while only Claude may touch it, so the user's clicks and keys never reach it. A scroll goes through. Claude's
// own input goes straight to the web view, so it works on under this.
@MainActor
final class ClaudeShield: NSView {
    weak var page: HushPage? {
        didSet { if page !== oldValue { takeDrops() } }
    }
    var cover = ClaudeCover.none {
        didSet {
            guard cover != oldValue else { return }
            isHidden = cover == .none
            // The fingers can lift over the page once it is the user's, so a swipe that began here would wait for its end forever.
            swipe = HistorySwipe()
            takeDrops()
            window?.invalidateCursorRects(for: self)
        }
    }
    var onTry: ((String) -> Void)?
    var onEnter: (() -> Void)?
    var rowMenu: (() -> NSMenu?)?
    private var swipe = HistorySwipe()

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        allowedTouchTypes.insert(.indirect)
        setAccessibilityElement(false)
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { cover == .all ? super.hitTest(point) : nil }
    // A page's own links leave their hand behind, so the arrow says the page takes no click now.
    override func resetCursorRects() { if cover == .all { addCursorRect(bounds, cursor: .arrow) } }

    private func takeDrops() {
        unregisterDraggedTypes()
        if cover == .all, let page { registerForDraggedTypes(page.dropTypes) }
    }

    // The hint says Claude has the page, which is only so under the whole cover.
    private func tried(_ what: String) { if cover == .all { onTry?(what) } }

    override func menu(for event: NSEvent) -> NSMenu? { rowMenu?() }
    override func mouseDown(with event: NSEvent) { tried("click") }
    override func otherMouseDown(with event: NSEvent) { tried("click") }
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menu(for: event) else { tried("click"); return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
    // AppKit gives a mouse event that a view leaves alone to the view behind it, which is the page, so these end here.
    override func mouseUp(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func rightMouseDragged(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func otherMouseDragged(with event: NSEvent) {}

    override func keyDown(with event: NSEvent) {
        if let way = Self.scroll(event) {
            page?.scroll(way, at: spots)
        } else if cover == .keys, event.keyCode == 48 {
            onEnter?()
        } else {
            tried("key")
        }
    }

    private static func scroll(_ event: NSEvent) -> PageScroll? {
        let held = event.modifierFlags.intersection([.shift, .control, .option, .command])
        return switch (event.keyCode, held) {
        case (49, []), (121, []), (125, .option): .pageDown
        case (49, .shift), (116, []), (126, .option): .pageUp
        case (125, []): .lineDown
        case (126, []): .lineUp
        case (125, .command), (119, []): .bottom
        case (126, .command), (115, []): .top
        default: nil
        }
    }

    // A key scrolls what lies under the pointer, or in the middle of the page when that has nowhere to go.
    private var spots: [CGPoint] {
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        guard let window else { return [middle] }
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(pointer) ? [pointer, middle] : [middle]
    }

    @objc func copy(_ sender: Any?) { tried("copy") }
    @objc func cut(_ sender: Any?) { tried("cut") }
    @objc func paste(_ sender: Any?) { tried("paste") }
    @objc func undo(_ sender: Any?) { tried("undo") }
    @objc func redo(_ sender: Any?) { tried("redo") }
    override func selectAll(_ sender: Any?) { tried("select all") }

    override func touchesBegan(with event: NSEvent) {
        if let at = HushPage.fingers(event) { swipe.begin(at: at) }
    }
    override func touchesMoved(with event: NSEvent) {
        if let at = HushPage.fingers(event) { swipe.move(to: at) }
    }
    override func touchesEnded(with event: NSEvent) {
        if let at = HushPage.fingers(event) { swipe.move(to: at) }
        if swipe.end() != nil { tried("swipe") }
    }
    override func touchesCancelled(with event: NSEvent) { swipe.cancel() }

    // The same rule as PageWebView's own, so a sideways swipe that would go back never scrolls the page either.
    override func scrollWheel(with event: NSEvent) {
        let ends = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        if event.momentumPhase.isEmpty, !event.phase.isEmpty, !ends, let page,
           swipe.scroll(deltaY: event.scrollingDeltaY, inverted: event.isDirectionInvertedFromDevice, can: page.canSwipe) { return }
        guard let host = page?.hostView, let above = host.superview else { return }
        host.hitTest(above.convert(event.locationInWindow, from: nil))?.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) { if event.phase.contains(.began) { tried("zoom") } }
    override func smartMagnify(with event: NSEvent) { tried("zoom") }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        tried("drop")
        return []
    }
}
