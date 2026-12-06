import AppKit
import HushCore

// scripts/install-webkit leaves a tested build in update/next.noindex while Hush runs, and Hush restarts into it once nothing would be
// lost and the user isn't there to see it. hush-update does the swap after Hush has exited.
@MainActor
final class Updater {
    struct Hooks {
        var busy: () -> [String]
        var typedAgo: () -> Double?
        var quit: () -> Void
        var toast: (String) -> Void
        var changed: () -> Void
    }

    private let dir: URL
    private let bundle: URL
    private let testing: Bool
    private let hooks: Hooks
    private let files = FileManager.default
    private var folder: DispatchSourceFileSystemObject?
    private var timer: DispatchSourceTimer?
    private var seenAt = ProcessInfo.processInfo.systemUptime
    private var wasShown = true
    private var pendingToast: String?
    private(set) var waiting: String?
    private(set) var state = "none"
    private(set) var applying = false
    // A test instance never becomes active or shows on screen, so a test says where the user is.
    var standIn: UpdatePolicy.Presence?

    // Spotlight calls an app by its staging folder's name for about 2 s after the swap, so a build waits under the bundle's own
    // name in a folder Spotlight skips.
    private func hold(_ step: String) -> URL { dir.appending(path: "\(step).noindex") }
    private var next: URL { hold("next").appending(path: bundle.lastPathComponent) }
    private var helper: URL { bundle.appending(path: "Contents/MacOS/hush-update") }

    init(dir: URL, bundle: URL, testing: Bool, hooks: Hooks) {
        self.dir = dir
        self.bundle = bundle
        self.testing = testing
        self.hooks = hooks
        if testing { standIn = .init(active: true, shown: true, unseenFor: 0, idleFor: 0) }
    }

    func start() {
        try? files.createDirectory(at: dir, withIntermediateDirectories: true)
        reportLast()
        let descriptor = open(dir.path, O_EVTONLY)
        if descriptor >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.folderChanged() } }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            folder = source
        } else {
            Log.line("update: can't watch \(dir.path), so a staged build waits for the next launch")
        }
        let center = NotificationCenter.default
        for name in [NSApplication.didResignActiveNotification, NSWindow.didChangeOcclusionStateNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.evaluate() } }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive() }
        }
        scan()
    }

    func becameActive() {
        showPending()
        evaluate()
    }

    private func showPending() {
        guard let text = pendingToast else { return }
        pendingToast = nil
        hooks.toast(text)
    }

    private func folderChanged() {
        if reportLast(), standIn?.active ?? NSApp.isActive { showPending() }
        scan()
    }

    private func scan() {
        guard !applying else { return }
        let info = NSDictionary(contentsOf: next.appending(path: "Contents/Info.plist"))
        let found = info.map { $0["HushCommit"] as? String ?? "an unnamed build" }
        guard found != waiting else { return }
        waiting = found
        seenAt = ProcessInfo.processInfo.systemUptime
        timer?.cancel()
        timer = nil
        hooks.changed()
        guard found != nil else { return note("none") }
        let ticks = DispatchSource.makeTimerSource(queue: .main)
        ticks.schedule(deadline: .now() + 15, repeating: 15)
        ticks.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.evaluate() } }
        ticks.resume()
        timer = ticks
        evaluate()
    }

    func evaluate() {
        guard waiting != nil, !applying else { return }
        switch UpdatePolicy.decide(busy: hooks.busy(), typedAgo: hooks.typedAgo(), presence()) {
        case .wait(let why): note("waiting: \(why)")
        case .apply(let relaunch): apply(relaunch)
        }
    }

    private func presence() -> UpdatePolicy.Presence {
        if let standIn { return standIn }
        let now = ProcessInfo.processInfo.systemUptime
        let shown = !NSApp.isHidden && NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) }
        // The window was on screen until this look, so the count starts now.
        if shown || wasShown || NSApp.isActive { seenAt = now }
        wasShown = shown
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        return .init(active: NSApp.isActive, shown: shown, unseenFor: now - seenAt, idleFor: idle)
    }

    // The user's own quit passes none, and then the swap runs with no check here, because no restart depends on it.
    func apply(_ relaunch: UpdatePolicy.Relaunch) {
        guard let rev = waiting, !applying else { return }
        try? files.removeItem(at: hold("applying"))
        do {
            try files.moveItem(at: hold("next"), to: hold("applying"))
        } catch {
            return note("waiting: the staged build can't move, \(error.localizedDescription)")
        }
        let staged = hold("applying").appending(path: bundle.lastPathComponent)
        applying = true
        let after: [UpdatePolicy.Relaunch: String] = [.front: "comes back in front", .background: "comes back behind the front app",
                                                      .hidden: "comes back hidden", .none: "stays quit"]
        note("applying, Hush \(after[relaunch] ?? relaunch.rawValue)")
        if relaunch == .none { return swap(staged, relaunch) }
        let helper = helper
        let target = bundle
        // A full shared pool held this check and the restart once (68 stuck helper reads), so it runs on a thread of its own.
        Thread.detachNewThread {
            let refused = Self.run(helper, ["verify", staged.path, target.path])
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let refused { return self.refuse(rev, why: refused) }
                    self.swap(staged, relaunch)
                    self.hooks.quit()
                }
            }
        }
    }

    private func refuse(_ rev: String, why: String) {
        try? files.removeItem(at: hold("failed"))
        try? files.moveItem(at: hold("applying"), to: hold("failed"))
        applying = false
        waiting = nil
        timer?.cancel()
        timer = nil
        hooks.changed()
        note("refused \(rev): \(why)")
    }

    private func swap(_ staged: URL, _ relaunch: UpdatePolicy.Relaunch) {
        let task = Process()
        task.executableURL = helper
        task.arguments = ["swap", String(ProcessInfo.processInfo.processIdentifier), staged.path, bundle.path, dir.path, relaunch.rawValue]
            + (testing ? ["--dry"] : [])
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            Log.line("FAIL update: hush-update didn't start: \(error.localizedDescription)")
        }
    }

    // Nil when the helper exits 0, else what it printed.
    nonisolated private static func run(_ tool: URL, _ arguments: [String]) -> String? {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = tool
        task.arguments = arguments
        task.standardOutput = pipe
        task.standardError = pipe
        do {
            try task.run()
        } catch {
            return "hush-update didn't start: \(error.localizedDescription)"
        }
        let said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        if task.terminationStatus == 0 { return nil }
        return said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "exit \(task.terminationStatus)" : OneLine.join(said)
    }

    private func note(_ text: String) {
        guard text != state else { return }
        state = text
        Log.line("update: \(waiting.map { "\($0) " } ?? "")\(text)")
        let status: [String: Any] = ["rev": waiting ?? NSNull(), "state": text, "at": ISO8601DateFormatter().string(from: Date())]
        if let data = try? JSONSerialization.data(withJSONObject: status, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appending(path: "status.json"), options: .atomic)
        }
    }

    // hush-update writes last.json about 5 s after it reopens Hush, so the folder watch reads it as well as the launch.
    @discardableResult
    private func reportLast() -> Bool {
        let file = dir.appending(path: "last.json")
        guard let data = try? Data(contentsOf: file),
              var last = try? JSONSerialization.jsonObject(with: data) as? [String: Any], last["reported"] == nil else { return false }
        let rev = last["rev"] as? String ?? "an unnamed build"
        if last["result"] as? String == "ok" {
            Log.line("update: now on \(rev)")
            if let opens = last["opens"] as? [Int], opens.count > 1 { Log.line("update: Hush came up after \(opens.count) opens, exits \(opens)") }
            if last["up"] as? Bool == false { Log.line("FAIL update: Hush didn't come up after the update to \(rev)") }
            pendingToast = "Updated to \(rev)"
        } else {
            Log.line("update: the update to \(rev) failed: \(last["result"] as? String ?? "no result")")
        }
        last["reported"] = true
        if let data = try? JSONSerialization.data(withJSONObject: last, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: file, options: .atomic)
        }
        return true
    }
}
