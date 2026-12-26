import AppKit
import CoreGraphics

// The Mac's idle time and screen lock for chrome.idle, looked at only when a listener needs the next change.
@MainActor
final class FaceIdle: NSObject {
    let lockNames: (locked: Notification.Name, unlocked: Notification.Name)
    private let look: () -> Void
    private var timer: Timer?
    private var locked = false
    private var turns = 0
    private var asking = false
    // A test can't make the Mac idle, so it sets the reading, which then holds for the rest of the run.
    private var stand: (idle: Double, at: TimeInterval)?

    init(testing: Bool, look: @escaping () -> Void) {
        self.look = look
        // Every app on the Mac hears the real notices, so a test instance follows names of its own.
        let prefix = testing ? "dev.hla.hush.test.\(getpid())" : "com.apple"
        lockNames = (.init(prefix + ".screenIsLocked"), .init(prefix + ".screenIsUnlocked"))
        super.init()
        // Without deliverImmediately macOS may hold a notice back until Hush is the active app.
        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(lock), name: lockNames.locked, object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(unlock), name: lockNames.unlocked, object: nil, suspensionBehavior: .deliverImmediately)
    }

    deinit { DistributedNotificationCenter.default().removeObserver(self) }

    func reading() -> (idleFor: Double, locked: Bool) {
        if let stand { return (stand.idle + ProcessInfo.processInfo.systemUptime - stand.at, locked) }
        askLock()
        // kCGAnyInputEventType is all ones, which Swift's enum has no case for.
        let any = unsafeBitCast(UInt32.max, to: CGEventType.self)
        return (CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any), locked)
    }

    func stand(idle: Double, locked: Bool) {
        stand = (idle, ProcessInfo.processInfo.systemUptime)
        turns += 1
        self.locked = locked
    }

    // One timer waits for the soonest change a listener can hear, and a lock or unlock looks at once.
    func wait(_ seconds: Double?) {
        stop()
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

    @objc private func lock() { turn(locked: true) }
    @objc private func unlock() { turn(locked: false) }

    private func turn(locked: Bool) {
        turns += 1
        self.locked = locked
        look()
    }

    // The window server has taken 2 seconds to answer, so it is asked off the main thread and a changed answer looks again.
    private func askLock() {
        guard !asking else { return }
        asking = true
        let before = turns
        Task { [weak self] in
            let now = await Self.lockedNow()
            guard let self else { return }
            asking = false
            if turns == before, now != locked { turn(locked: now) }
        }
    }

    private nonisolated static func lockedNow() async -> Bool {
        await Task.detached(priority: .utility) {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            return session?["CGSSessionScreenIsLocked"] as? Bool == true
        }.value
    }
}
