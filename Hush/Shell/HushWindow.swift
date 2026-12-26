import AppKit
import HushCore

// A lent tab's agent can focus a field, and WebKit then pulls the window's focus out of the user's field, so the view says when to refuse.
@MainActor
protocol HoldsOffFocus: AnyObject {
    var holdsOffFocus: Bool { get }
}

final class HushWindow: NSWindow {
    // Test runs keep the window off every screen, so AppKit must not pull it back on.
    var placeOffscreen = false
    // Test runs set this so the engine and the responder chain see a key window while the system keyboard stays with the user.
    var actsKey = false

    // AppKit sends the same insertNewline: for Return and Shift+Return, so the find bar reads Shift from here.
    private(set) var keyDownFlags: NSEvent.ModifierFlags = []

    override var isKeyWindow: Bool { actsKey || super.isKeyWindow }

    // A test window sits on no screen, which AppKit always calls covered, so debug.occlusion can say covered or shown for it.
    var standInOcclusion: NSWindow.OcclusionState?
    override var occlusionState: NSWindow.OcclusionState { standInOcclusion ?? super.occlusionState }

    // AppKit ends the user's editing before it asks the new responder, so the window refuses first, and never during the user's own events.
    @discardableResult override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if !handlingInput, !shellFocuses, responder !== firstResponder, (responder as? HoldsOffFocus)?.holdsOffFocus == true { return false }
        guard super.makeFirstResponder(responder) else { return false }
        onFocus?(firstResponder)
        return true
    }

    // A menu key reaches the shell outside sendEvent, so the shell's own page focus says it comes from Hush.
    var shellFocuses = false

    var onFocus: ((NSResponder?) -> Void)?
    var onMouseDown: ((NSEvent) -> Void)?
    var onKeyDown: ((NSEvent) -> Void)?
    var onEscape: ((NSEvent.ModifierFlags) -> Bool)?
    var onKeyEquivalent: ((NSEvent) -> Bool)?
    var onScroll: ((NSEvent) -> Bool)?
    private(set) var lastInput: TimeInterval = 0

    // debug.swipe hands its scrolls to the view under its point, so this keeps the window's own say in where they go.
    func deliverScroll(_ event: NSEvent, to view: NSView) {
        if onScroll?(event) != true { view.scrollWheel(with: event) }
    }

    // A title-bar move ends in the window server after the click returns, and tiling or zoom moves a window with no click, so this listens for the moves themselves.
    var onFrameSettled: ((NSRect) -> Void)? {
        didSet {
            guard frameWatch.isEmpty else { return }
            let center = NotificationCenter.default
            frameWatch = [
                center.addObserver(forName: NSWindow.didMoveNotification, object: self, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { if self?.inLiveResize == false { self?.frameSettled() } }
                },
                center.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: self, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.frameSettled() }
                },
            ]
        }
    }
    private var frameWatch: [NSObjectProtocol] = []

    override func close() {
        frameWatch.forEach(NotificationCenter.default.removeObserver)
        frameWatch = []
        super.close()
    }

    private func frameSettled() {
        guard isVisible, !placeOffscreen, !styleMask.contains(.fullScreen) else { return }
        onFrameSettled?(frame)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            keyDownFlags = event.modifierFlags
            onKeyDown?(event)
            if event.keyCode == 36 || event.keyCode == 76 { lastInput = ProcessInfo.processInfo.systemUptime }
            if event.keyCode == 53, onEscape?(event.modifierFlags.intersection(.deviceIndependentFlagsMask)) == true { return }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            onMouseDown?(event)
            if event.type == .leftMouseDown, event.clickCount == 2, inTitleRow?(event.locationInWindow) == true {
                titleBarDoubleClick()
                return
            }
        case .leftMouseUp:
            lastInput = ProcessInfo.processInfo.systemUptime
        case .scrollWheel:
            if onScroll?(event) == true { return }
        default:
            break
        }
        handlingInput = true
        defer { handlingInput = false }
        super.sendEvent(event)
    }
    private var handlingInput = false

    // The shell's own views cover the title bar, so AppKit never sees its double-click and the window acts on it here.
    var inTitleRow: ((NSPoint) -> Bool)?
    private(set) var titleActions = (count: 0, last: TitleBarAction?.none)

    private func titleBarDoubleClick() {
        let globals = UserDefaults.standard
        let action = TitleBarAction.from(action: globals.string(forKey: "AppleActionOnDoubleClick"),
                                         legacyMinimize: globals.bool(forKey: "AppleMiniaturizeOnDoubleClick"))
        titleActions = (titleActions.count + 1, action)
        // A zoom would size a test window to a real screen and move it there, so a test instance only notes the action.
        guard !placeOffscreen else { return }
        switch action {
        case .zoom: zoom(nil)
        case .minimize: miniaturize(nil)
        case .none: break
        }
    }

    override var isMainWindow: Bool { actsKey || super.isMainWindow }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        placeOffscreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    // Menu shortcuts go before the page, so Cmd+R and Cmd+L work while web content has focus.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // A page view takes Ctrl+Escape as a key equivalent before sendEvent would see it.
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.type == .keyDown, event.keyCode == 53, !flags.isEmpty, onEscape?(flags) == true { return true }
        if onKeyEquivalent?(event) == true { return true }
        if event.type == .keyDown, Self.pageFirst(event.charactersIgnoringModifiers, flags),
           !(firstResponder is NSText), super.performKeyEquivalent(with: event) { return true }
        if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    // Drawing sites run their own undo and Google Docs its own select all, so the page sees these keys before the Edit menu.
    private static func pageFirst(_ key: String?, _ flags: NSEvent.ModifierFlags) -> Bool {
        let held = flags.intersection([.command, .shift, .option, .control])
        switch key?.lowercased() {
        case "z": return held == .command || held == [.command, .shift]
        case "a": return held == .command
        default: return false
        }
    }
}

extension NSWindow {
    // AppKit slides a sheet's window onto a screen while the sheet shows, which put a test window where the user clicked it.
    // The slide comes from a private helper, so a test instance makes its move zero, and S40 catches a macOS that renames it.
    static func stopSheetsMovingWindows() {
        guard let helper = NSClassFromString("NSSheetMoveHelper"),
              let method = class_getInstanceMethod(helper, NSSelectorFromString("_parentFrameDeltaForCurrentProgress")) else {
            Log.line("no NSSheetMoveHelper delta to stop, so sheets may pull test windows on screen")
            return
        }
        let none: @convention(block) (AnyObject) -> CGSize = { _ in .zero }
        method_setImplementation(method, imp_implementationWithBlock(none))
    }

    // A display change moves every window on no screen onto one past constrainFrameRect, which put a test window under the user's clicks.
    static func stopScreenAdjustments() {
        guard let method = class_getInstanceMethod(NSWindow.self, NSSelectorFromString("_adjustWindowToScreen")) else {
            Log.line("no _adjustWindowToScreen to stop, so a display change may pull test windows on screen")
            return
        }
        let none: @convention(block) (AnyObject) -> Void = { _ in }
        method_setImplementation(method, imp_implementationWithBlock(none))
    }
}
