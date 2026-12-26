import AppKit
import HushCore
import os
import WebKit

// The color resolves in updateLayer, so an appearance change repaints the blank in the new one.
final class PageBackdrop: NSView {
    private static let color = NSColor(name: nil) { look in
        look.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 18 / 255, green: 18 / 255, blue: 18 / 255, alpha: 1) : .white
    }
    var blank = false { didSet { if blank != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizesSubviews = true
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = blank ? Self.color.cgColor : nil }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

// Edit > Paste and Match Style sends pasteAndMatchStyle:, which WKWebView calls pasteAsPlainText:, so the view answers both.
final class PageWebView: WKWebView, HoldsOffFocus {
    weak var owner: HushPage?
    // WebKit drops a move outside the visible rect of the view that holds its window's focus, and a hidden task page's rect
    // is empty, so a driven page answers its bounds while it hides.
    var reachesHidden = false
    // The size mode clips a frame to its room, so a driven move to a part outside the room reads the whole view.
    var reachesAll = false
    var agentCalls = 0
    var holdsOffFocus: Bool { agentCalls > 0 }
    private var pointerAreas: [NSTrackingArea] = []
    // WebKit hears the pointer through tracking areas even under another view, so they come off while only Claude may touch the page.
    var ignoresPointer = false {
        didSet {
            guard ignoresPointer != oldValue else { return }
            // The fingers can lift over whatever covers the page, so a swipe that began here would wait for its end forever.
            historySwipe = HistorySwipe()
            dropArrow()
            if ignoresPointer {
                pointerAreas = trackingAreas.filter { $0.owner !== self }
                pointerAreas.forEach(removeTrackingArea)
            } else {
                pointerAreas.forEach(addTrackingArea)
                pointerAreas = []
            }
        }
    }
    // A test instance starts no native drag at all, since one would follow the user's real pointer.
    static var refusesDrags = false
    static var silent = false
    var agentDownAt: TimeInterval?
    var onRefusedDrag: (() -> Void)?
    // An agent's press arrives with agentPresses set, so any other press that asks for the page's menu is the user's own.
    var agentPresses = false
    var onOwnMenuPress: (() -> Void)?
    private static let plain = NSSelectorFromString("pasteAsPlainText:")
    private static let matchStyle = NSSelectorFromString("pasteAndMatchStyle:")
    // A method declared in Swift makes each Selector(("pasteAndMatchStyle:")) in the shell warn, so it is added at run time.
    private static let added: Bool = {
        let send: @convention(block) (NSObject, Any?) -> Void = { view, sender in _ = view.perform(plain, with: sender) }
        return class_addMethod(PageWebView.self, matchStyle, imp_implementationWithBlock(send), "v@:@")
    }()

    static let live = NSHashTable<PageWebView>.weakObjects()

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        _ = Self.added
        super.init(frame: frame, configuration: configuration)
        Self.live.add(self)
        // The swipe reads the fingers off the trackpad, which AppKit hands only to a view that asks.
        allowedTouchTypes.insert(.indirect)
        // A page's own focus(), like an autofocus field, makes WebKit take the window's focus from the command bar, where Chromium leaves it, so only the shell and a click move focus into the page.
        WebKitSPI.setShouldSuppressFirstResponderChanges.set(self, true)
        if Self.silent { keepSilent() }
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    // WKWebView answers Back, Forward and Stop itself, so the menu and toolbar would skip the shell's own, which closes a link's tab at its start.
    private static let shellActions: Set<Selector> = Set(["goBack:", "goForward:", "stopLoading:"].map(NSSelectorFromString))
    override func responds(to selector: Selector!) -> Bool {
        if let selector, Self.shellActions.contains(selector) { return false }
        return super.responds(to: selector)
    }

    // A window has one undo manager for everything in it, so a page's edits in there would answer Cmd+Z from the address field.
    private lazy var edits = Edits(of: self)
    override var undoManager: UndoManager? { edits }

    // WebKit clears a page's edits when its view changes windows, and a tab the user leaves does that, so its Cmd+Z would be dead once they come back.
    override func viewWillMove(toWindow window: NSWindow?) {
        edits.moving = true
        defer { edits.moving = false }
        super.viewWillMove(toWindow: window)
    }

    private final class Edits: UndoManager {
        var moving = false
        private weak var view: PageWebView?

        init(of view: PageWebView) { self.view = view }

        override func removeAllActions(withTarget target: Any) {
            if !moving { super.removeAllActions(withTarget: target) }
        }

        // AppKit ends a step with each of the user's events and Claude's edits come without one, so a form Claude filled would all go with one Cmd+Z.
        override func registerUndo(withTarget target: Any, selector: Selector, object: Any?) {
            guard let page = view?.owner, page.agentRig != nil, !page.isUsers, !isUndoing, !isRedoing else {
                return super.registerUndo(withTarget: target, selector: selector, object: object)
            }
            groupsByEvent = false
            beginUndoGrouping()
            super.registerUndo(withTarget: target, selector: selector, object: object)
            endUndoGrouping()
            groupsByEvent = true
        }

        // WebKit names an edit after it registers it, and a name with no step open would open one.
        override func setActionName(_ name: String) {
            if groupingLevel > 0 { super.setActionName(name) }
        }
    }

    // WebKit leaves both to the window, which only knows its own manager, so the page's view takes them first.
    @objc func undo(_ sender: Any?) { edits.undo() }
    @objc func redo(_ sender: Any?) { edits.redo() }

    // WebKit spends a click into an inactive window on raising it where Chromium also clicks the page, and a test window is never key, so the page takes the click as Chromium does.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // The web process takes the script before the clear that WebKit's resign sends, so the script still reads the selection.
    // An agent's keys type nothing in a page with no selection, so a page Claude drives skips that clear.
    override func resignFirstResponder() -> Bool {
        FindMark.keep(self)
        WebKitSPI.keepSelection(in: self, owner?.agentRig != nil)
        return super.resignFirstResponder()
    }

    // WebKit sends a key the page didn't use back through NSApp.sendEvent as the same object, so the view keeps the last one it took.
    weak var handed: NSEvent?
    override func keyDown(with event: NSEvent) {
        handed = event
        // Chromium gives a page no activation for Escape, so it opens nothing either.
        if event.keyCode != 53 { tookInput(byAgent: HushPage.sentByAgent(event)) }
        super.keyDown(with: event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handed = event
        let taken = super.performKeyEquivalent(with: event)
        if taken { tookInput(byAgent: false) }
        return taken
    }

    var historySwipe = HistorySwipe()
    var swipeArrow: SwipeArrow?
    override func touchesBegan(with event: NSEvent) {
        if let at = Self.fingers(event) { historySwipe.begin(at: at) }
        super.touchesBegan(with: event)
    }
    override func touchesMoved(with event: NSEvent) {
        if let at = Self.fingers(event) {
            historySwipe.move(to: at)
            trackSwipe()
        }
        super.touchesMoved(with: event)
    }
    override func touchesEnded(with event: NSEvent) {
        if let at = Self.fingers(event) { historySwipe.move(to: at) }
        finishSwipe()
        super.touchesEnded(with: event)
    }
    override func touchesCancelled(with event: NSEvent) {
        historySwipe.cancel()
        dropArrow()
        super.touchesCancelled(with: event)
    }
    // Momentum and a mouse wheel's notches carry no gesture phase, and the gesture's own end always reaches the page so its scroll ends.
    override func scrollWheel(with event: NSEvent) {
        let ends = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        guard !ignoresPointer, event.momentumPhase.isEmpty, !event.phase.isEmpty, !ends else { return super.scrollWheel(with: event) }
        let keeps = historySwipe.scroll(deltaY: event.scrollingDeltaY, inverted: event.isDirectionInvertedFromDevice, can: swipeCan)
        trackSwipe()
        if !keeps { super.scrollWheel(with: event) }
    }

    // The shell asks whether a field has focus with no send type, as Chromium answers it, and WebKit answers only for a selection
    // and the legacy string type, so the view asks WebKit that way.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if sendType == nil, returnType == .string {
            let legacy = NSPasteboard.PasteboardType("NSStringPboardType")
            if super.validRequestor(forSendType: legacy, returnType: legacy) as AnyObject? === self { return self }
        }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case Self.matchStyle: return responds(to: Self.plain)
        case #selector(undo(_:)): return edits.canUndo
        case #selector(redo(_:)):
            // The window writes a field's "Redo Typing" into this item, so the page writes its own over it.
            (item as? NSMenuItem)?.title = edits.redoMenuItemTitle
            return edits.canRedo
        default: return super.validateUserInterfaceItem(item)
        }
    }

    // WebKit starts a drag with the mouse down it kept and a native drag follows the user's pointer, so a drag from the agent's own press never starts.
    override func beginDraggingSession(with items: [NSDraggingItem], event: NSEvent, source: NSDraggingSource) -> NSDraggingSession {
        let agents = event.timestamp == agentDownAt
        guard agents || Self.refusesDrags else { return super.beginDraggingSession(with: items, event: event, source: source) }
        if agents {
            Log.line("webkit: refused a native drag from an agent's press")
            onRefusedDrag?()
        }
        let session = NSDraggingSession()
        // WebKit tells the page a drag began whatever comes back, so the page hears that it ended a turn later.
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.window else { return }
            source.draggingSession?(session, endedAt: window.convertPoint(toScreen: event.locationInWindow), operation: [])
        }
        return session
    }

    override func rightMouseDown(with event: NSEvent) {
        if !agentPresses { onOwnMenuPress?() }
        tookInput(byAgent: agentPresses)
        super.rightMouseDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if !agentPresses, event.modifierFlags.contains(.control) { onOwnMenuPress?() }
        tookInput(byAgent: agentPresses)
        super.mouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        tookInput(byAgent: agentPresses)
        super.otherMouseDown(with: event)
    }

    // WebKit's gesture ends 1 s into a timer where Chromium's activation lasts 5 s, so the view keeps when the user last pressed or typed in it.
    // What a page asks for after Claude's press or key is Claude's doing, so that press or key clears the user's.
    private(set) var inputAt: TimeInterval?
    private func tookInput(byAgent: Bool) {
        inputAt = byAgent ? nil : ProcessInfo.processInfo.systemUptime
    }

    // A window.open takes the activation it used, as in Chromium, so a second one needs another press or key.
    func spendInput() -> TimeInterval? {
        defer { inputAt = nil }
        return inputAt.map { ProcessInfo.processInfo.systemUptime - $0 }
    }

    override var visibleRect: NSRect {
        let rect = super.visibleRect
        if reachesAll { return bounds }
        return reachesHidden && rect.isEmpty && isHiddenOrHasHiddenAncestor ? bounds : rect
    }
}
