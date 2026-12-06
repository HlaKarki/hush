import Foundation
import HushCore
import os

// The trace of what Hush just did, kept in memory and saved as a hiccup report.
enum Tracer {
    private static let ring = OSAllocatedUnfairLock(initialState: TraceRing(home: NSHomeDirectory()))

    // Naming a stack reads symbol tables, so it runs here and never on the main thread. The queue is serial, so the cap needs no lock.
    static let naming = DispatchQueue(label: "hush.hiccups", qos: .utility)
    nonisolated(unsafe) private static var stallLines = LogCap(20)

    private static let tick: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1e9
    }()

    // A stall and its samples are joined by their began value, so every clock reading goes through this one conversion.
    static func seconds(_ ticks: UInt64) -> Double { Double(ticks) * tick }

    static func ticks(_ seconds: Double) -> UInt64 { UInt64(seconds / tick) }

    static var now: Double { seconds(mach_absolute_time()) }

    static func note(_ what: TraceEntry.What, at: Double = now) {
        ring.withLock { $0.add(TraceEntry(at: at, what: what)) }
    }

    static func stalled(began: Double, ms: Double, phase: TraceEntry.Phase) {
        note(.stall(began: began, ms: ms, phase: phase), at: began + ms / 1000)
        guard ms >= TraceLimits.logged * 1000 else { return }
        naming.async { logStall(began: began, ms: ms, phase: phase) }
        saveIfDue(ms: ms, reason: "stall")
    }

    private static func logStall(began: Double, ms: Double, phase: TraceEntry.Phase) {
        let names = StackNames()
        let stacks = samples(of: began, in: ring.withLock { $0.since(began) }).map(names.stack)
        let phase = phase == .work && FrameName.drawing(stacks) ? .drawing : phase
        stallLines.say(HiccupReport.line(ms: ms, phase: phase, samples: stacks), last: "stall: no more stall lines this launch", to: Log.line)
    }

    static func state() -> JSON {
        let (entries, counts) = ring.withLock { ($0.count, $0.counts) }
        return [
            "watch": StallWatch.on ? "on" : "off", "entries": JSON(entries), "stalls": .array(counts.stalls.map { JSON($0) }),
            "late": JSON(counts.late), "loads": JSON(counts.loads), "awake": JSON(StallWatch.awake), "fired": JSON(StallWatch.fired),
            "reports": .array(reports.map(JSON.string)),
        ]
    }

    struct Snapshot: Sendable {
        var entries: [TraceEntry]
        var counts: TraceCounts
        var now: Double
        var saved: Date
        var reason: String
        var window: Double
        var lost: Double?
        var system: HiccupReport.System
        var awake: Double
        var open: Double?
    }

    static func snapshot(reason: String, window: Double = TraceLimits.window) -> Snapshot {
        let now = now
        // Read before the copy, so a stretch that ends between the two still finds its samples.
        let open = StallWatch.open
        let (entries, counts, lost) = ring.withLock { ($0.since(now - window), $0.counts, $0.lost) }
        var load = [Double](repeating: 0, count: 3)
        getloadavg(&load, 3)
        let info = ProcessInfo.processInfo
        let shown = Thread.isMainThread ? MainActor.assumeIsolated { shown() } : nil
        let system = HiccupReport.System(load: load, cores: info.activeProcessorCount, thermal: thermal(info.thermalState), lowPower: info.isLowPowerModeEnabled,
                                         hz: shown?.hz, up: now, pages: shown?.pages, live: shown?.live)
        return Snapshot(entries: entries, counts: counts, now: now, saved: Date(), reason: reason, window: window, lost: lost, system: system, awake: StallWatch.awake, open: open)
    }

    static func build(_ snapshot: Snapshot) -> JSON {
        let (entries, names) = named(snapshot.entries, open: snapshot.open)
        return HiccupReport.json(entries: entries, now: snapshot.now, saved: snapshot.saved, reason: snapshot.reason,
                                 commit: Bundle.main.infoDictionary?["HushCommit"] as? String, window: snapshot.window, lost: snapshot.lost, system: snapshot.system,
                                 counts: snapshot.counts, awake: snapshot.awake, name: { names[Int($0)] })
    }

    @MainActor
    static func report(reason: String, window: Double = TraceLimits.window) async -> JSON {
        let snapshot = snapshot(reason: reason, window: window)
        return await withCheckedContinuation { done in naming.async { done.resume(returning: build(snapshot)) } }
    }
}
