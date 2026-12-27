import AppKit
import HushCore

@MainActor
struct FakeInput {
    let window: NSWindow?
    let littles: [LittleWindow]

    func key(_ key: String, modifiers: [String], in panel: NSWindow? = nil) throws -> JSON {
        guard let main = panel ?? window else { throw ControlFailure("no_window", "there is no window for key events") }
        // A sheet takes the keyboard while it's up, the same as for the user.
        let sheet = panel == nil || littles.contains(where: { $0.window === panel }) ? main.attachedSheet : nil
        let win = sheet ?? main
        guard let (code, base) = KeyCodes.lookup(key) else {
            // An emoji has no key code, so it goes straight into the focused field the way the emoji picker puts it in.
            guard key.count == 1, modifiers.isEmpty, let editor = win.firstResponder as? NSTextView else {
                throw ControlFailure("unknown_key", "no key code for \(key)")
            }
            editor.insertText(key, replacementRange: NSRange(location: NSNotFound, length: 0))
            return ["key": JSON(key), "clicked": .null]
        }
        let flags = try Self.modifierFlags(modifiers)
        // Real key events keep Shift in charactersIgnoringModifiers (Shift+Tab is backtab), and menus match on that.
        let typed = flags.contains(.shift) ? (base == "\t" ? "\u{19}" : base.uppercased()) : base
        var clicked: String?
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: win.windowNumber, context: nil, characters: typed,
                                               charactersIgnoringModifiers: typed, isARepeat: false, keyCode: code) else {
                throw ControlFailure("key_failed", "NSEvent refused \(key)")
            }
            // NSApp.sendEvent drops keys while Hush is inactive, so deliver in AppKit's order: menu shortcut, then the window.
            // AppKit fires a button's key equivalent only in the key window, and a test sheet never is, so click it here.
            if type == .keyDown, let sheet, let button = Self.buttons(in: sheet.contentView).first(where: {
                !$0.keyEquivalent.isEmpty && $0.keyEquivalent == event.charactersIgnoringModifiers }) {
                clicked = button.title
                button.performClick(nil)
                continue
            }
            if type == .keyDown, !flags.isDisjoint(with: [.command, .control]) {
                let keyboard = KeyCodes.keyboardEvent(code, flags: flags) ?? event
                if win.performKeyEquivalent(with: keyboard) { continue }
                // AppKit hands a key the sheet doesn't use to the main menu, so Ctrl+Tab works under a sheet.
                if sheet != nil, NSApp.mainMenu?.performKeyEquivalent(with: keyboard) == true { continue }
            }
            win.sendEvent(event)
        }
        return ["key": JSON(key), "clicked": JSON(clicked)]
    }

    // AppKit ends an undo step after each event it takes off its queue, and fake input never sits there, so an empty event goes through it.
    static func passEvent() async {
        let mark = Int.random(in: 1...Int(Int32.max))
        guard let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: 0, context: nil, subtype: 0, data1: mark, data2: 0) else { return }
        var monitor: Any?
        await withCheckedContinuation { passed in
            var waiting: CheckedContinuation<Void, Never>? = passed
            let done: @MainActor @Sendable () -> Void = {
                waiting?.resume()
                waiting = nil
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { taken in
                if taken.data1 == mark { done() }
                return taken
            }
            NSApp.postEvent(event, atStart: false)
            // A nested loop like a menu's leaves the event in the queue.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: done)
        }
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    static func modifierFlags(_ names: [String]) throws -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        for name in names {
            switch name {
            case "cmd": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "opt", "alt": flags.insert(.option)
            case "ctrl": flags.insert(.control)
            default: throw ControlFailure("unknown_modifier", "no modifier \(name)")
            }
        }
        return flags
    }

    func postLateKeys(_ ages: [Double]) throws {
        guard let window else { throw ControlFailure("no_window", "there is no window for key events") }
        let now = ProcessInfo.processInfo.systemUptime
        for age in ages {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: now - age / 1000,
                                               windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                               isARepeat: false, keyCode: 80) else {
                throw ControlFailure("key_failed", "NSEvent refused a late key")
            }
            NSApp.postEvent(event, atStart: false)
        }
    }

    // debug.key sends a key with its modifiers down and never lifts them, so this is how a test lets go of Ctrl.
    func flags(_ modifiers: [String]) throws -> JSON {
        guard let window else { throw ControlFailure("no_window", "there is no window for key events") }
        guard let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: try Self.modifierFlags(modifiers),
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                           keyCode: 59) else {
            throw ControlFailure("key_failed", "NSEvent refused a flags change")
        }
        NSApp.sendEvent(event)
        return ["modifiers": .array(modifiers.map { JSON($0) })]
    }

    static func buttons(in view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        return ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { buttons(in: $0) }
    }

    func contextMenu(at point: NSPoint, in panel: NSWindow?) throws -> NSMenu {
        guard let win = panel ?? window, let content = win.contentView else { throw ControlFailure("no_window", "there is no window for a menu") }
        let location = NSPoint(x: point.x, y: content.bounds.height - point.y)
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: location, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
            throw ControlFailure("menu_failed", "NSEvent refused a right click at \(point)")
        }
        var view = content.hitTest(location)
        var menu: NSMenu?
        while let candidate = view, menu == nil {
            // A pop-up button's items are the menu a click opens.
            menu = (candidate as? NSPopUpButton)?.menu ?? candidate.menu(for: event)
            view = candidate.superview
        }
        guard let menu else { throw ControlFailure("no_menu", "nothing at \(point) has a menu") }
        return menu
    }

    // A real context menu runs its own mouse tracking loop, so this asks the view for its menu and picks the item.
    func chooseMenuItem(at point: NSPoint, title: String, in panel: NSWindow?) throws -> JSON {
        var menu = try contextMenu(at: point, in: panel)
        let path = title.components(separatedBy: " > ")
        for (step, name) in path.enumerated() {
            // Opening a menu asks its delegate to update it first, so a test choice does too.
            menu.delegate?.menuNeedsUpdate?(menu)
            guard let index = menu.items.firstIndex(where: { $0.title == name }) else {
                throw ControlFailure("no_item", "the menu has \(menu.items.map(\.title)), not \(name)")
            }
            if step == path.count - 1 {
                if !Self.dim(menu.items[index], in: menu) { menu.performActionForItem(at: index) }
            } else if let submenu = menu.items[index].submenu {
                menu = submenu
            } else if let picker = menu.items[index].view as? MenuChoices, step == path.count - 2 {
                guard picker.choices.contains(path[step + 1]) else {
                    throw ControlFailure("no_item", "\(name) has \(picker.choices), not \(path[step + 1])")
                }
                let reply: JSON = ["items": .array(picker.choices.map { JSON($0) }), "checked": .array([picker.chosen].compactMap { $0 }.map { JSON($0) })]
                picker.choose(path[step + 1])
                return reply
            } else {
                throw ControlFailure("no_item", "\(name) has no submenu")
            }
        }
        return ["items": .array(menu.items.map { JSON($0.title) }),
                "checked": .array(menu.items.filter { $0.state == .on }.map { JSON($0.title) }),
                "dim": .array(menu.items.filter { Self.dim($0, in: menu) }.map { JSON($0.title) })]
    }

    // Reads a main menu submenu by its title or a "View > Developer" path without opening it or picking anything.
    func mainMenu(path title: String) throws -> JSON {
        guard var menu = NSApp.mainMenu else { throw ControlFailure("no_menu", "there is no main menu") }
        for name in title.components(separatedBy: " > ") {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            guard let item = menu.items.first(where: { $0.title == name }), let submenu = item.submenu else {
                throw ControlFailure("no_item", "the menu has \(menu.items.map(\.title)), not \(name)")
            }
            menu = submenu
        }
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        return ["items": .array(menu.items.map { JSON($0.title) }),
                "checked": .array(menu.items.filter { $0.state == .on }.map { JSON($0.title) }),
                "dim": .array(menu.items.filter { !$0.isSeparatorItem && $0.submenu == nil && !$0.isEnabled }.map { JSON($0.title) })]
    }

    // AppKit dims an item with no action in a menu that enables its own items, and nothing validates a menu a test never opens.
    static func dim(_ item: NSMenuItem, in menu: NSMenu) -> Bool {
        guard !item.isSeparatorItem, item.submenu == nil, item.view == nil else { return false }
        return menu.autoenablesItems ? item.action == nil : !item.isEnabled
    }

    // The point is in window content points from the top left, the same frame as debug.capture's image.
    // A double-click is two down and up pairs, the second with clickCount 2, the way AppKit numbers a real one.
    // A test that changes what is under the pointer between the two clicks sends them apart, the second with from 2.
    func click(at point: NSPoint, button: String = "left", from first: Int = 1, count: Int = 1,
                           flags: NSEvent.ModifierFlags = [], hold: TimeInterval = 0, in panel: NSWindow? = nil) async throws -> JSON {
        guard let win = panel ?? window, let content = win.contentView else { throw ControlFailure("no_window", "there is no window to click") }
        guard ["left", "right", "middle", "back"].contains(button) else {
            throw ControlFailure("bad_args", "args.button must be left, right, middle or back")
        }
        // A view rebuilt after the test's last state read has no frame until layout runs, so the click would miss it.
        content.layoutSubtreeIfNeeded()
        let location = NSPoint(x: point.x, y: content.bounds.height - point.y)
        let hit = content.hitTest(location)
        if button == "middle" || button == "back" {
            try otherClick(at: location, number: button == "middle" ? 2 : 3, in: win)
            return ["hit": JSON(hit.map { String(describing: type(of: $0)) } ?? "nothing")]
        }
        let types: [NSEvent.EventType] = button == "right"
            ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        for click in first...count {
            let events = try types.map { type in
                guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: flags,
                                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: click, pressure: type == types[0] ? 1 : 0) else {
                    throw ControlFailure("click_failed", "NSEvent refused a click at \(point)")
                }
                return event
            }
            if hold > 0, hit is NSControl || hit is NSTextView {
                // A tracking loop inside a main queue job, as this verb is, never runs the main queue, so the click goes from the run loop as the user's does.
                // A plain NSTextField returns from its mouse down at once and acts on the up later, so the verb answers once the up has landed.
                nonisolated(unsafe) let press = events[0], release = events[1]
                await withCheckedContinuation { done in
                    RunLoop.main.perform(inModes: [.common]) {
                        MainActor.assumeIsolated {
                            let up = Timer(timeInterval: hold, repeats: false) { _ in
                                NSApp.postEvent(release, atStart: false)
                                RunLoop.main.add(Timer(timeInterval: 0.05, repeats: false) { _ in done.resume() }, forMode: .common)
                            }
                            RunLoop.main.add(up, forMode: .common)
                            // AppKit's stuck gesture check sees only dequeued events and fails a field editor's press mid-hold, so the down goes through the queue as the user's does.
                            NSApp.postEvent(press, atStart: false)
                        }
                    }
                }
                continue
            }
            // A control or text view runs a tracking loop on mouse down that waits for the mouse up, so the up goes in the queue first.
            if hit is NSControl || hit is NSTextView {
                NSApp.postEvent(events[1], atStart: false)
                win.sendEvent(events[0])
                // A plain NSButton on macOS 27 tracks without a loop and sometimes drops an up left waiting in the queue,
                // so the up goes in right behind the down.
                if let up = NSApp.nextEvent(matching: NSEvent.EventTypeMask(type: types[1]), until: .distantPast,
                                            inMode: .default, dequeue: true) {
                    NSApp.sendEvent(up)
                }
            } else {
                for event in events { win.sendEvent(event) }
            }
        }
        return ["hit": JSON(hit.map { String(describing: type(of: $0)) } ?? "nothing")]
    }

    // AppKit's mouseEvent(with:) numbers every other button 0, so these come from CGEvents, which are never posted.
    // An event with no window reads its CGEvent point flipped on the primary screen as its location in the window.
    func otherClick(at location: NSPoint, number: UInt32, in win: NSWindow) throws {
        let height = NSScreen.screens.first?.frame.height ?? 0
        let spot = CGPoint(x: location.x, y: height - location.y)
        let events = try [CGEventType.otherMouseDown, .otherMouseUp].map { type in
            guard let button = CGMouseButton(rawValue: number),
                  let made = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: spot,
                                     mouseButton: button),
                  let event = NSEvent(cgEvent: made), event.buttonNumber == Int(number) else {
                throw ControlFailure("click_failed", "CGEvent refused button \(number) at \(location)")
            }
            return event
        }
        for event in events { win.sendEvent(event) }
    }

    // The page swipe follows trackpad touches, so the swipe sends fake touches with phased CGEvent scrolls 16 ms apart.
    // dx is finger travel, positive to the right.
    // Swipe navigation needs "Swipe between pages" on in System Settings. press false goes on with a swipe held with
    // release false, and hold waits that many ms with the fingers still before they lift.
    func swipe(at point: NSPoint, dx: Double, steps: Int, hold: Double, press: Bool, release: Bool, cancel: Bool) async throws -> JSON {
        guard let win = window, let content = win.contentView else { throw ControlFailure("no_window", "there is no window to swipe in") }
        let location = NSPoint(x: point.x, y: content.bounds.height - point.y)
        guard let hit = content.hitTest(location) else {
            throw ControlFailure("swipe_failed", "nothing at \(point) takes a swipe")
        }
        func scroll(_ phase: Int64, _ fingers: Double) throws -> NSEvent {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0,
                                   wheel2: Int32(fingers), wheel3: 0),
                  let inverted = CGEventField(rawValue: 137) else {
                throw ControlFailure("swipe_failed", "CGEvent refused a scroll event")
            }
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            // Natural scrolling, so the scroll moves with the fingers the way it does on the user's trackpad.
            cg.setIntegerValueField(inverted, value: 1)
            // The swipe reads its speed from event times, and an unposted CGEvent has time 0.
            cg.timestamp = CGEventTimestamp(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
            // An unposted CGEvent sits at the user's real cursor, so it gets the swipe's own point the way a wheel notch does.
            cg.location = CGPoint(x: location.x, y: (NSScreen.screens.first?.frame.height ?? 0) - location.y)
            guard let made = NSEvent(cgEvent: cg) else { throw ControlFailure("swipe_failed", "NSEvent refused a scroll event") }
            return made
        }
        func deliver(_ event: NSEvent) {
            if let win = win as? HushWindow { win.deliverScroll(event, to: hit) } else { hit.scrollWheel(with: event) }
        }
        let touches = FakeTouches.event()
        if press {
            FakeTouches.move(to: NSPoint(x: 0.4, y: 0.5), phase: .began)
            let began = try scroll(1, 0)
            hit.touchesBegan(with: touches)
            deliver(began)
            try await Task.sleep(for: .milliseconds(80))
        }
        // Each step sends whole points, so the steps carry their rounding and the travel adds up to dx.
        var sent = 0.0
        for step in 1...max(1, steps) {
            let delta = (dx * Double(step) / Double(max(1, steps))).rounded() - sent
            sent += delta
            FakeTouches.move(to: NSPoint(x: FakeTouches.position.x + delta / 1000, y: 0.5), phase: .moved)
            let moved = try scroll(2, delta)
            hit.touchesMoved(with: touches)
            deliver(moved)
            try await Task.sleep(for: .milliseconds(16))
        }
        if hold > 0 { try await Task.sleep(for: .milliseconds(Int(hold))) }
        if release {
            FakeTouches.move(to: FakeTouches.position, phase: cancel ? .cancelled : .ended)
            let ended = try scroll(cancel ? 8 : 4, 0)
            if cancel { hit.touchesCancelled(with: touches) } else { hit.touchesEnded(with: touches) }
            deliver(ended)
        }
        return ["hit": JSON(String(describing: type(of: hit)))]
    }

    // A mouse wheel's notches come as line scrolls with no phase, which is how the sidebar tells them from a trackpad.
    // Each notch hit-tests again, since a Space switch mid-spin swaps the row under the pointer as it does for a mouse.
    // A press clicks first in the same main thread turn, so no frame or timer of what it started runs before the first notch.
    func wheel(at point: NSPoint, dx: Double, dy: Double, count: Int, pixels: Bool = false, press: NSPoint? = nil) async throws -> JSON {
        var hits: [String] = []
        if let press { _ = try await click(at: press) }
        for index in 0..<max(1, count) {
            if index > 0 { try await Task.sleep(for: .milliseconds(30)) }
            guard let content = window?.contentView else {
                throw ControlFailure("no_window", "there is no window to scroll in")
            }
            let location = NSPoint(x: point.x, y: content.bounds.height - point.y)
            guard let hit = content.hitTest(location) else {
                throw ControlFailure("wheel_failed", "nothing at \(point) takes a scroll")
            }
            hits.append(String(describing: type(of: hit)))
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: pixels ? .pixel : .line, wheelCount: 2,
                                   wheel1: Int32(dy.rounded()),
                                   wheel2: Int32(dx.rounded()), wheel3: 0) else {
                throw ControlFailure("wheel_failed", "CGEvent refused a scroll event")
            }
            // An unposted CGEvent has time 0, so it gets the uptime in nanoseconds that NSEvent reads as event time.
            // An event with no window reads its CGEvent point flipped on the primary screen as its location, which WebKit takes the wheel's target from.
            cg.location = CGPoint(x: location.x, y: (NSScreen.screens.first?.frame.height ?? 0) - location.y)
            cg.timestamp = CGEventTimestamp(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
            guard let made = NSEvent(cgEvent: cg) else {
                throw ControlFailure("wheel_failed", "NSEvent refused a scroll event")
            }
            hit.scrollWheel(with: made)
        }
        return ["hits": .array(hits.map { JSON($0) })]
    }

    // A drag moves in small steps with a pause between, so the sidebar sees motion the way it would from a trackpad.
    // A drag held without release leaves the button down, so a test can read state mid-drag and finish it with press false.
    func drag(from start: NSPoint, to end: NSPoint, press: Bool, release: Bool) async throws -> JSON {
        guard let win = window, let content = win.contentView else { throw ControlFailure("no_window", "there is no window to drag in") }
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            let location = NSPoint(x: point.x, y: content.bounds.height - point.y)
            guard let made = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                                                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else {
                throw ControlFailure("drag_failed", "NSEvent refused a drag at \(point)")
            }
            return made
        }
        if press { let down = try event(.leftMouseDown, start); win.sendEvent(down) }
        let steps = 12
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let dragged = try event(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
            win.sendEvent(dragged)
            try await Task.sleep(for: .milliseconds(16))
        }
        if release { let up = try event(.leftMouseUp, end); win.sendEvent(up) }
        return ["steps": JSON(steps)]
    }
}

enum KeyCodes {
    // ANSI virtual key codes. The engine reads the code for DOM `code`, so it has to match a real keyboard.
    private static let table: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
        "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
        ".": 47, " ": 49, "`": 50,
    ]
    private static let named: [String: (UInt16, String)] = [
        "return": (36, "\r"), "tab": (48, "\t"), "space": (49, " "), "delete": (51, "\u{7f}"),
        "escape": (53, "\u{1b}"), "left": (123, "\u{f702}"), "right": (124, "\u{f703}"),
        "down": (125, "\u{f701}"), "up": (126, "\u{f700}"), "forwarddelete": (117, "\u{f728}"),
        "home": (115, "\u{f729}"), "end": (119, "\u{f72b}"), "pageup": (116, "\u{f72c}"), "pagedown": (121, "\u{f72d}"),
    ]

    // Menus match a made event's Shift loosely (Ctrl+2 hits a Ctrl+Shift+2 item), so shortcuts get the event the
    // keyboard would send. It's built from the key code and never posted, so nothing leaves Hush.
    static func keyboardEvent(_ code: UInt16, flags: NSEvent.ModifierFlags) -> NSEvent? {
        guard let made = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true) else { return nil }
        var mask: CGEventFlags = []
        if flags.contains(.shift) { mask.insert(.maskShift) }
        if flags.contains(.control) { mask.insert(.maskControl) }
        if flags.contains(.option) { mask.insert(.maskAlternate) }
        if flags.contains(.command) { mask.insert(.maskCommand) }
        made.flags = mask
        return NSEvent(cgEvent: made)
    }

    static func lookup(_ key: String) -> (UInt16, String)? {
        if let entry = named[key] { return entry }
        let lower = key.lowercased()
        if let code = table[lower] { return (code, lower) }
        return key.count == 1 ? (0, key) : nil
    }
}

// AppKit can't make an NSTouch, so debug.swipe's two fingers are bare instances that read shared state, since a Swift
// stored property can't live in zeroed memory.
@MainActor
enum FakeTouches {
    nonisolated(unsafe) static var position = NSPoint.zero
    nonisolated(unsafe) static var phase: NSTouch.Phase = .began
    nonisolated(unsafe) static var all: Set<NSTouch> = []

    static func move(to point: NSPoint, phase: NSTouch.Phase) {
        position = point
        self.phase = phase
    }

    static func event() -> NSEvent {
        if all.isEmpty {
            all = [class_createInstance(FirstFinger.self, 0) as! NSTouch, class_createInstance(SecondFinger.self, 0) as! NSTouch]
        }
        return class_createInstance(FakeTouchEvent.self, 0) as! NSEvent
    }
}

private class FirstFinger: NSTouch, @unchecked Sendable {
    override var normalizedPosition: NSPoint { FakeTouches.position }
    override var phase: NSTouch.Phase { FakeTouches.phase }
    override var identity: any NSCopying & NSObjectProtocol { NSNumber(value: 1) }
    override var isResting: Bool { false }
    override var deviceSize: NSSize { NSSize(width: 160, height: 100) }
}

private final class SecondFinger: FirstFinger, @unchecked Sendable {
    override var normalizedPosition: NSPoint { NSPoint(x: FakeTouches.position.x + 0.1, y: FakeTouches.position.y) }
    override var identity: any NSCopying & NSObjectProtocol { NSNumber(value: 2) }
}

private final class FakeTouchEvent: NSEvent {
    override func touches(matching phase: NSTouch.Phase, in view: NSView?) -> Set<NSTouch> {
        FakeTouches.all.filter { phase.contains($0.phase) }
    }
    override func allTouches() -> Set<NSTouch> { FakeTouches.all }
    override var type: NSEvent.EventType { .gesture }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
}
