import Foundation
import HushCore

// A tab hidden past its limit sleeps so its renderer frees memory, and showing it reloads it in place.
@MainActor
final class TabSleep {
    private struct Hidden {
        weak var page: HushPage?
        var since: TimeInterval
        var timer: DispatchWorkItem?
    }

    private let override: TimeInterval?
    private let sleepsRestored: Bool
    private let kind: (HushPage) -> SleepPolicy.Kind
    // systemUptime stops while the Mac sleeps, like the asyncAfter timers, so a closed lid doesn't age a tab.
    private let now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var hiddenPages: [ObjectIdentifier: Hidden] = [:]
    // Every pane of a shown split counts as shown.
    private var shownPages = Set<ObjectIdentifier>()
    private var stopped = false
    private(set) var level = SleepPolicy.Pressure.normal
    private var source: DispatchSourceMemoryPressure?

    // A test instance passes watchesSystem false, so a busy Mac can't change a scenario.
    init(override: TimeInterval?, sleepsRestored: Bool = true, watchesSystem: Bool, kind: @escaping (HushPage) -> SleepPolicy.Kind) {
        self.override = override
        self.sleepsRestored = sleepsRestored
        self.kind = kind
        guard watchesSystem else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let event = source?.data else { return }
            MainActor.assumeIsolated { self?.pressure(SleepPolicy.Pressure(bits: event.rawValue)) }
        }
        source.resume()
        self.source = source
        readPressure()
    }

    // The source doesn't tell every app about every change, so a launch, a tab that hides and a tab that falls due read the level too.
    private func readPressure() {
        guard source != nil else { return }
        var bits: UInt32 = 0
        var size = MemoryLayout<UInt32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &bits, &size, nil, 0) == 0 { pressure(SleepPolicy.Pressure(bits: UInt(bits))) }
    }

    func hidden(_ page: HushPage) {
        let key = ObjectIdentifier(page)
        shownPages.remove(key)
        guard !stopped else { return }
        readPressure()
        hiddenPages[key]?.timer?.cancel()
        hiddenPages[key] = Hidden(page: page, since: now(), timer: nil)
        arm(page)
    }

    private func limit(_ page: HushPage) -> TimeInterval {
        SleepPolicy.limit(kind: kind(page), pressure: level, override: override)
    }

    private func left(_ page: HushPage) -> TimeInterval {
        guard let hidden = hiddenPages[ObjectIdentifier(page)] else { return 0 }
        return SleepPolicy.remaining(limit: limit(page), hiddenFor: now() - hidden.since)
    }

    // A refused discard can answer after the user shows the tab again, so a re-arm never touches the shown page.
    private func arm(_ page: HushPage, after delay: TimeInterval? = nil) {
        let key = ObjectIdentifier(page)
        guard !stopped, !shownPages.contains(key) else { return }
        var entry = hiddenPages[key] ?? Hidden(page: page, since: now() - limit(page), timer: nil)
        entry.timer?.cancel()
        // The kind can change while the tab is hidden, so a timer that fires early arms again for what is left.
        let timer = DispatchWorkItem { [weak self, weak page] in
            guard let self, let page else { return }
            readPressure()
            let left = left(page)
            if left > 0.05 { return arm(page, after: left) }
            hiddenPages[key]?.timer?.cancel()
            hiddenPages[key]?.timer = nil
            sleep(page)
        }
        entry.timer = timer
        hiddenPages[key] = entry
        DispatchQueue.main.asyncAfter(deadline: .now() + (delay ?? left(page)), execute: timer)
    }

    // The oldest hidden tab goes first and each one after it waits a beat, so a pressure event doesn't discard every page in one turn.
    func pressure(_ next: SleepPolicy.Pressure) {
        guard next != level else { return }
        level = next
        let live = hiddenPages.values.compactMap { entry in entry.page.map { (page: $0, since: entry.since) } }
            .filter { !$0.page.asleep }.sorted { $0.since < $1.since }
        var due = 0
        for (page, _) in live {
            let remaining = left(page)
            if remaining <= 0 {
                arm(page, after: Double(due) * 0.2)
                due += 1
            } else {
                arm(page)
            }
        }
        Log.line("memory pressure \(next.rawValue), hidden tabs due: \(due)")
    }

    // Testing only: makes a hidden page look older, so a scenario reaches a limit of an hour or more in seconds.
    func debugAge(_ page: HushPage, by seconds: TimeInterval) {
        guard hiddenPages[ObjectIdentifier(page)] != nil else { return }
        hiddenPages[ObjectIdentifier(page)]?.since -= seconds
        arm(page)
    }

    // A restored tab needs no renderer until the user shows it, so it sleeps before its load commits.
    // The engine starts restored loads a few at a time and refuses a discard before a tab's load starts, so each tab also asks at its own start.
    func sleepRestored(_ page: HushPage) {
        guard sleepsRestored else { return }
        page.onLoadStart = { [weak self, weak page] in
            if let page { self?.sleepNow(page) }
        }
        sleepNow(page)
    }

    // A discard after the commit loses the page's typed text until its next state sync, so a page that committed stays awake.
    private func sleepNow(_ page: HushPage) {
        guard !stopped, !shownPages.contains(ObjectIdentifier(page)), !page.asleep, !page.committed else { return }
        page.discard { [weak self, weak page] slept in
            guard let self, let page else { return }
            // The user can show the tab while its discard is on the way, so a page that slept under them wakes at once.
            if slept, shownPages.contains(ObjectIdentifier(page)) { return page.wake() }
            if slept, page.committed { Log.line("a restored tab slept after its load committed, so text typed into it may be gone") }
        }
    }

    func shown(_ page: HushPage) {
        hiddenPages.removeValue(forKey: ObjectIdentifier(page))?.timer?.cancel()
        shownPages.insert(ObjectIdentifier(page))
        page.onLoadStart = nil
    }

    func forget(_ page: HushPage) {
        hiddenPages.removeValue(forKey: ObjectIdentifier(page))?.timer?.cancel()
        shownPages.remove(ObjectIdentifier(page))
    }

    func stop() {
        stopped = true
        source?.cancel()
        hiddenPages.values.forEach { $0.timer?.cancel() }
        hiddenPages = [:]
    }

    // The engine refuses a discard until a turn's hold on the page is released, a moment after its lend ends, so a tab the turn woke asks once more.
    func sleepAgain(_ page: HushPage) { sleep(page, again: true) }

    private func sleep(_ page: HushPage, again: Bool = false) {
        guard !stopped, !shownPages.contains(ObjectIdentifier(page)), !page.asleep else { return }
        // Sleep would lose the sound, the waiting dialog, the agent's lend or the floating video, so the tab gets another try, at most ten minutes on.
        let retry = SleepPolicy.retry(limit: limit(page))
        if page.isAudible || page.holdsDialog || page.lent || page.pip != nil { return arm(page, after: retry) }
        page.discard { [weak self, weak page] slept in
            guard !slept, let self, let page else { return }
            guard again else { return arm(page, after: retry) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak page] in
                if let page { self?.sleep(page) }
            }
        }
    }
}
