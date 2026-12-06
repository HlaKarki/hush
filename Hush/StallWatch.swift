import Foundation
import HushCore
import HushSample

enum StallWatch {
    private enum Cell: Int, CaseIterable { case last, woke, wokeCPU, fired, slept, sleptUnwatched, lastSeenAwake }

    private static let cells: UnsafeMutablePointer<hush_cell_t> = {
        let cells = UnsafeMutablePointer<hush_cell_t>.allocate(capacity: Cell.allCases.count)
        cells.initialize(repeating: hush_cell_t(), count: Cell.allCases.count)
        return cells
    }()
    private static func cell(_ cell: Cell) -> UnsafeMutablePointer<hush_cell_t> { cells + cell.rawValue }

    private static let every = Tracer.ticks(TraceLimits.sampleEvery)
    private static let hang = Tracer.ticks(TraceLimits.hang)

    private(set) static var on = false
    private static var timer: Int32 = -1
    private static var main: thread_act_t = 0
    nonisolated(unsafe) private static var observers: [CFRunLoopObserver] = []
    @MainActor private static var clock = StallClock()

    static var awake: Double {
        let slept = Double(bitPattern: hush_cell_load(cell(.slept)))
        let woke = hush_cell_load(cell(.woke))
        return hush_cell_load(cell(.last)) == 0 ? slept : slept + Tracer.seconds(mach_absolute_time() &- woke)
    }
    static var open: Double? {
        let last = hush_cell_load(cell(.last))
        return last == 0 ? nil : Tracer.seconds(last)
    }

    static var fired: Int { Int(hush_cell_load(cell(.fired))) }

    @MainActor
    static func start() {
        main = pthread_mach_thread_np(pthread_self())
        timer = hush_timer_make()
        guard timer >= 0 else { return Log.line("stall watch off: no kqueue, errno \(errno)") }
        let first = CFRunLoopObserverCreate(nil, CFRunLoopActivity.allActivities.rawValue, true, CFIndex.min, { _, activity, _ in
            MainActor.assumeIsolated {
                switch activity {
                case .entry: StallWatch.pass(.entry)
                case .beforeTimers: StallWatch.pass(.timers)
                case .beforeSources: StallWatch.pass(.sources)
                case .beforeWaiting: StallWatch.pass(.drawing)
                case .afterWaiting: StallWatch.pass(.woke)
                case .exit: StallWatch.pass(.exit)
                default: break
                }
            }
        }, nil)
        let last = CFRunLoopObserverCreate(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max, { _, _, _ in
            MainActor.assumeIsolated { StallWatch.pass(.sleeps) }
        }, nil)
        guard let first, let last else { return Log.line("stall watch off: a run loop observer could not be made") }
        var attributes = pthread_attr_t()
        pthread_attr_init(&attributes)
        pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INTERACTIVE, 0)
        pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED)
        var thread: pthread_t?
        let made = pthread_create(&thread, &attributes, { _ in StallWatch.run() }, nil)
        pthread_attr_destroy(&attributes)
        guard made == 0 else { return Log.line("stall watch off: the watch thread could not start, error \(made)") }
        observers = [first, last]
        for observer in observers { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
        on = true
        pass(.woke)
    }

    // A run loop already asleep in this mode passes observers added now only after it wakes, so it gets one wakeup.
    private static func cover() {
        let loop = CFRunLoopGetMain()
        guard let mode = CFRunLoopCopyCurrentMode(loop), !CFRunLoopContainsObserver(loop, observers[0], mode) else { return }
        for observer in observers { CFRunLoopAddObserver(loop, observer, mode) }
        CFRunLoopWakeUp(loop)
        Log.line("stall watch: now watches run loop mode \(mode.rawValue)")
    }

    @MainActor
    private static func pass(_ point: StallClock.Point) {
        let ticks = mach_absolute_time()
        endUnwatchedSleep()
        step(point, at: ticks)
    }

    @MainActor
    private static func endUnwatchedSleep() {
        let stretch = hush_cell_load(cell(.sleptUnwatched))
        guard stretch != 0 else { return }
        hush_cell_store(cell(.sleptUnwatched), 0)
        if stretch == hush_cell_load(cell(.last)) { step(.sleeps, at: hush_cell_load(cell(.lastSeenAwake))) }
    }

    @MainActor
    private static func step(_ point: StallClock.Point, at ticks: UInt64) {
        if clock.wakes(at: point) {
            hush_cell_store(cell(.wokeCPU), clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))
            hush_cell_store(cell(.woke), ticks)
            hush_timer_arm(timer, ticks + every)
        }
        let last = point == .sleeps ? 0 : ticks
        if let stall = clock.pass(point, at: Tracer.seconds(ticks)) {
            Tracer.stalled(began: stall.began, ms: stall.ms, phase: stall.phase) { hush_cell_store(cell(.last), last) }
        } else {
            hush_cell_store(cell(.last), last)
        }
        if point == .sleeps { hush_timer_cancel(timer) }
        if point == .sleeps || point == .woke { hush_cell_store(cell(.slept), clock.awake.bitPattern) }
    }

    private static func run() -> UnsafeMutableRawPointer? {
        pthread_setname_np("hush stall watch")
        let frames = UnsafeMutablePointer<UInt>.allocate(capacity: TraceLimits.frames)
        var stall: UInt64 = 0
        var taken = 0
        var hung = false
        var lastAwake: UInt64 = 0
        var looked = (ticks: UInt64(0), cpu: UInt64(0))
        while true {
            let at = hush_cell_load(cell(.last))
            if at == 0 {
                guard hush_timer_wait(timer) == 1 else { return nil }
                hush_cell_store(cell(.fired), hush_cell_load(cell(.fired)) + 1)
                continue
            }
            if at != stall {
                (stall, taken, hung, lastAwake) = (at, 0, false, 0)
            }
            let now = mach_absolute_time()
            if now < at + every {
                wait(until: at + every)
                continue
            }
            if CFRunLoopIsWaiting(CFRunLoopGetMain()) {
                if lastAwake != 0, hush_cell_load(cell(.last)) == at {
                    hush_cell_store(cell(.lastSeenAwake), lastAwake)
                    hush_cell_store(cell(.sleptUnwatched), at)
                }
                cover()
                wait(until: now + every)
                continue
            }
            lastAwake = now
            let due = at + Tracer.ticks(StallClock.sampleDue(after: taken))
            if now < due {
                wait(until: min(due, now + every))
                continue
            }
            let woke = hush_cell_load(cell(.woke))
            let base = looked.ticks >= woke ? looked : (ticks: woke, cpu: hush_cell_load(cell(.wokeCPU)))
            let sample = hush_sample(main, frames, Int32(TraceLimits.frames), cell(.last), at)
            if sample.count < 0 { continue }
            taken += 1
            if sample.count > 0 {
                looked = (now, sample.cpu_ns)
                let wall = Tracer.seconds(now - base.ticks) * 1e9
                let cpu = sample.cpu_ns == 0 || wall <= 0 ? nil : min(1, max(0, (Double(sample.cpu_ns) - Double(base.cpu)) / wall))
                let state: TraceEntry.RunState = switch sample.state {
                case HUSH_RUN_RUNNING: .running
                case HUSH_RUN_WAITING: .waiting
                default: .other
                }
                let began = Tracer.seconds(at)
                Tracer.note(.sample(began: began, afterMs: (Tracer.seconds(now) - began) * 1000, state: state, cpu: cpu,
                                    frames: Array(UnsafeBufferPointer(start: frames, count: Int(sample.count)))), at: Tracer.seconds(now))
            }
            if !hung, now - at >= hang {
                hung = true
                Tracer.saveNow(reason: "hang")
            }
        }
    }

    // A signal can end the wait early, so the caller reads the clock again after it.
    private static func wait(until ticks: UInt64) {
        mach_wait_until(ticks)
        hush_cell_store(cell(.fired), hush_cell_load(cell(.fired)) + 1)
    }
}
