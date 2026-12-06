import AppKit

// A test window on a screen sits under the user's real clicks, so a test instance fails its run when one gets there and sends it back.
@MainActor
final class ScreenWatch {
    private var caught: Set<ObjectIdentifier> = []
    private var popups: Set<ObjectIdentifier> = []

    func start() {
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification,
                     NSWindow.didExposeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            center.addObserver(forName: name, object: nil, queue: nil) { _ in
                // Naming a stack's frames takes about 2 ms and a launch posts these a few times, so only the addresses are kept until a window fails.
                let frames = Thread.callStackReturnAddresses
                // A regroup puts its windows back in the same turn, so only a window still there afterwards counts.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self.check(why: name.rawValue, frames: frames) }
                }
            }
        }
    }

    // The window server moves a child window with no notice, so each debug verb looks too.
    func check(why: String, frames: [NSNumber]? = nil) {
        let screens = NSScreen.screens.map(\.frame)
        for window in NSApp.windows where window.isVisible {
            let id = ObjectIdentifier(window)
            // macOS's AutoFill popup joins a window as a child, and AppKit then moves that window's other children onto a screen.
            if String(describing: type(of: window)).hasPrefix("SP"), popups.insert(id).inserted {
                Log.line("FAIL macOS AutoFill popup in a test instance: \(type(of: window)), seen on \(why)")
            }
            let frame = window.frame
            guard screens.contains(where: { $0.intersects(frame) }) else {
                caught.remove(id)
                continue
            }
            guard caught.insert(id).inserted else { continue }
            let parent = window.parent.map { " child of \($0.title) at \(Int($0.frame.minX))" } ?? ""
            Log.line("FAIL test window on a screen: \(type(of: window)) \(window.title) at \(Int(frame.minX)),\(Int(frame.minY)) "
                + "\(Int(frame.width))x\(Int(frame.height))\(parent), seen on \(why)" + (frames.map { "\n" + Self.names($0) } ?? ""))
            window.setFrameOrigin(NSPoint(x: -20000, y: frame.minY))
            caught.remove(id)
        }
    }

    private static func names(_ frames: [NSNumber]) -> String {
        var addresses = frames.dropFirst(7).prefix(16).map { UnsafeMutableRawPointer(bitPattern: $0.uintValue) }
        guard let symbols = backtrace_symbols(&addresses, Int32(addresses.count)) else { return "" }
        defer { free(symbols) }
        return (0..<addresses.count).compactMap { symbols[$0].map { String(cString: $0) } }.joined(separator: "\n")
    }
}
