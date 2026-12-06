import AppKit
import CoreGraphics

// The Mac's idle time and screen lock for chrome.idle, looked at only when a listener needs the next change.
@MainActor
final class FaceIdle {
    private let look: () -> Void
    private var timer: Timer?
    private var watching = false
    // A test can't make the Mac idle or lock it, so it sets the reading, which then holds for the rest of the run.
    private var stand: (idle: Double, locked: Bool, at: TimeInterval)?

    init(look: @escaping () -> Void) { self.look = look }

    func reading() -> (idleFor: Double, locked: Bool) {
        if let stand { return (stand.idle + ProcessInfo.processInfo.systemUptime - stand.at, stand.locked) }
        // kCGAnyInputEventType is all ones, which Swift's enum has no case for.
        let any = unsafeBitCast(UInt32.max, to: CGEventType.self)
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
        // The session dictionary is the one place macOS says the screen is locked without asking the user for anything.
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (idle, session?["CGSSessionScreenIsLocked"] as? Bool == true)
    }

    func stand(idle: Double, locked: Bool) {
        stand = (idle, locked, ProcessInfo.processInfo.systemUptime)
    }

    // One timer waits for the soonest change a listener can hear, and a lock or unlock looks at once.
    func wait(_ seconds: Double?) {
        stop()
        watchLock()
        guard let seconds else { return }
        timer = Timer.scheduledTimer(withTimeInterval: max(seconds, 1), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
    }

    var armed: Bool { timer != nil }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func watchLock() {
        guard !watching else { return }
        watching = true
        let center = DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            center.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.look() }
            }
        }
    }
}
