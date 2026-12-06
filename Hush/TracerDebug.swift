import AppKit
import HushCore

extension Tracer {
    enum StallHow: String { case busy, wait, draw, event, loop }

    @inline(never)
    static func debugStall(ms: Double, wait: Bool) {
        let end = mach_absolute_time() + ticks(ms / 1000)
        while mach_absolute_time() < end {
            if wait { mach_wait_until(end) }
        }
    }

    // A run loop in a mode of its own, the way a held menu or a framework's private wait runs one. The far timer keeps the mode from ending at once.
    @inline(never)
    static func debugLoop(ms: Double, mode name: String) {
        let mode = CFRunLoopMode(name as CFString)
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 86400, 0, 0, 0) { _ in }
        CFRunLoopAddTimer(CFRunLoopGetMain(), timer, mode)
        CFRunLoopRunInMode(mode, ms / 1000, false)
        CFRunLoopRemoveTimer(CFRunLoopGetMain(), timer, mode)
    }

    @MainActor private static var stallEvents = 0

    @MainActor
    static func debugStall(ms: Double, how: StallHow, mode: String, busy: Double, in window: NSWindow?) async throws {
        switch how {
        case .loop:
            debugStall(ms: busy, wait: false)
            debugLoop(ms: ms, mode: mode)
        case .busy, .wait:
            debugStall(ms: ms, wait: how == .wait)
        case .draw:
            guard let content = window?.contentView else { throw ControlFailure("no_window", "no main window") }
            let view = StallView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
            await withCheckedContinuation { done in
                view.stall = (ms, { done.resume() })
                content.addSubview(view)
                view.needsLayout = true
            }
            view.removeFromSuperview()
        case .event:
            let subtype: Int16 = 0x4854
            stallEvents += 1
            let mine = stallEvents
            guard let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: now,
                                                 windowNumber: 0, context: nil, subtype: subtype, data1: mine, data2: 0) else {
                throw ControlFailure("no_event", "AppKit made no event")
            }
            var monitor: Any?
            await withCheckedContinuation { done in
                monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { event in
                    guard event.subtype.rawValue == subtype, event.data1 == mine else { return event }
                    debugStall(ms: ms, wait: false)
                    done.resume()
                    return nil
                }
                NSApp.postEvent(event, atStart: false)
            }
            monitor.map(NSEvent.removeMonitor)
        }
    }

    private final class StallView: NSView {
        var stall: (ms: Double, done: () -> Void)?

        override func layout() {
            super.layout()
            guard let (ms, done) = stall else { return }
            stall = nil
            Tracer.debugStall(ms: ms, wait: false)
            done()
        }
    }
}
