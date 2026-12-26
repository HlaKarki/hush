import AppKit
import HushCore

// Lies over Claude's page while nobody has taken the task over, so the user's clicks and keys never reach the page. A scroll goes
// through. Claude's own input goes straight to the web view, so it works on under this.
@MainActor
final class ClaudeShield: NSView {
    weak var page: HushPage? {
        didSet {
            guard page !== oldValue else { return }
            unregisterDraggedTypes()
            if let page { registerForDraggedTypes(page.dropTypes) }
        }
    }
    var onTry: ((String) -> Void)?
    var rowMenu: (() -> NSMenu?)?
    private var swipe = HistorySwipe()

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        allowedTouchTypes.insert(.indirect)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // A page's own links leave their hand behind, so the arrow says the page takes no click now.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func menu(for event: NSEvent) -> NSMenu? { rowMenu?() }
    override func mouseDown(with event: NSEvent) { onTry?("click") }
    override func otherMouseDown(with event: NSEvent) { onTry?("click") }
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menu(for: event) else { onTry?("click"); return }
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
        guard let way = Self.scroll(event) else { onTry?("key"); return }
        page?.scroll(way)
    }

    private static func scroll(_ event: NSEvent) -> PageScroll? {
        let held = event.modifierFlags.intersection([.shift, .control, .option, .command])
        return switch (event.keyCode, held) {
        case (49, []), (121, []): .pageDown
        case (49, .shift), (116, []): .pageUp
        case (125, []): .lineDown
        case (126, []): .lineUp
        case (125, .command), (119, []): .bottom
        case (126, .command), (115, []): .top
        default: nil
        }
    }

    @objc func copy(_ sender: Any?) { onTry?("copy") }
    @objc func cut(_ sender: Any?) { onTry?("cut") }
    @objc func paste(_ sender: Any?) { onTry?("paste") }
    @objc func undo(_ sender: Any?) { onTry?("undo") }
    @objc func redo(_ sender: Any?) { onTry?("redo") }
    override func selectAll(_ sender: Any?) { onTry?("select all") }

    override func touchesBegan(with event: NSEvent) {
        if let at = HushPage.fingers(event) { swipe.begin(at: at) }
    }
    override func touchesMoved(with event: NSEvent) {
        if let at = HushPage.fingers(event) { swipe.move(to: at) }
    }
    override func touchesEnded(with event: NSEvent) {
        if let at = HushPage.fingers(event) { swipe.move(to: at) }
        if swipe.end() != nil { onTry?("swipe") }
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

    override func magnify(with event: NSEvent) { if event.phase.contains(.began) { onTry?("zoom") } }
    override func smartMagnify(with event: NSEvent) { onTry?("zoom") }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        onTry?("drop")
        return []
    }
}
