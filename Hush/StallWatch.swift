import Foundation
import HushCore
import HushSample

// The main thread passes a checkpoint at every run loop observer call, and a gap of 30 ms or more between two is a stall.
// The watch thread reads only these cells while the main thread may be stuck, so neither side takes a lock to share them.
enum StallWatch {
    private enum Cell: Int, CaseIterable { case last, woke, wokeCPU, fired, slept }

    private static let cells: UnsafeMutablePointer<hush_cell_t> = {
        let cells = UnsafeMutablePointer<hush_cell_t>.allocate(capacity: Cell.allCases.count)
        cells.initialize(repeating: hush_cell_t(), count: Cell.allCases.count)
        return cells
    }()
    private static func cell(_ cell: Cell) -> UnsafeMutablePointer<hush_cell_t> { cells + cell.rawValue }

    private static let every = Tracer.ticks(TraceLimits.sampleEvery)
    private static let second = Tracer.ticks(1)
    private static let hang = Tracer.ticks(TraceLimits.hang)

    private(set) static var on = false
    private static var timer: Int32 = -1
    private static var main: thread_act_t = 0
    nonisolated(unsafe) private static var observers: [CFRunLoopObserver] = []
    nonisolated(unsafe) private static var clock = StallClock()
    nonisolated(unsafe) private static var asleep = true

    // The watch thread reads this while the main thread is stuck, so it comes from the cells rather than the clock.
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

    // Runs on the main thread before anything else, so the launch's work up to the first run loop turn shows as one gap.
    static func start() {
        main = pthread_mach_thread_np(pthread_self())
        timer = hush_timer_make()
        guard timer >= 0 else { return Log.line("stall watch off: no kqueue, errno \(errno)") }
        let first = CFRunLoopObserverCreate(nil, CFRunLoopActivity.allActivities.rawValue, true, CFIndex.min, { _, activity, _ in
            switch activity {
            case .entry: StallWatch.pass(.entry)
            case .beforeTimers: StallWatch.pass(.timers)
            case .beforeSources: StallWatch.pass(.sources)
            case .beforeWaiting: StallWatch.pass(.drawing)
            case .afterWaiting: StallWatch.pass(.woke)
            case .exit: StallWatch.pass(.exit)
            default: break
            }
        }, nil)
        let last = CFRunLoopObserverCreate(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max, { _, _, _ in
            StallWatch.pass(.sleeps)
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

    // The observers start in the common modes only, so a mode the thread is found asleep in without them gets them from the watch thread.
    // That sleep began before they were there, so one wakeup lets the thread pass them and the watch thread park.
    private static func cover() {
        let loop = CFRunLoopGetMain()
        guard let mode = CFRunLoopCopyCurrentMode(loop), !CFRunLoopContainsObserver(loop, observers[0], mode) else { return }
        for observer in observers { CFRunLoopAddObserver(loop, observer, mode) }
        CFRunLoopWakeUp(loop)
        Log.line("stall watch: now watches run loop mode \(mode.rawValue)")
    }

    private static func pass(_ point: StallClock.Point) {
        let ticks = mach_absolute_time()
        if point == .sleeps {
            hush_cell_store(cell(.last), 0)
            hush_timer_cancel(timer)
            asleep = true
        } else {
            // A wake with no sleep seen means the thread slept in a run loop mode nobody watched, so it starts a new wake as StallClock does.
            if asleep || point == .woke {
                asleep = false
                hush_cell_store(cell(.wokeCPU), clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))
                hush_cell_store(cell(.woke), ticks)
                hush_timer_arm(timer, ticks + every)
            }
            hush_cell_store(cell(.last), ticks)
        }
        let stall = clock.pass(point, at: Tracer.seconds(ticks))
        if point == .sleeps || point == .woke { hush_cell_store(cell(.slept), clock.awake.bitPattern) }
        guard let stall else { return }
        Tracer.stalled(began: stall.began, ms: stall.ms, phase: stall.phase)
    }

    // After the 20th sample a stall is sampled on each whole second from its start, so one lands at the 3 s hang.
    private static func due(after taken: Int) -> UInt64 {
        taken < TraceLimits.samples ? UInt64(taken + 1) * every : UInt64(taken - TraceLimits.samples + 1) * second
    }

    // Between hush_sample's suspend and resume only Mach calls run, so whatever lock the main thread holds then, nothing here waits on it.
    private static func run() -> UnsafeMutableRawPointer? {
        pthread_setname_np("hush stall watch")
        let frames = UnsafeMutablePointer<UInt>.allocate(capacity: TraceLimits.frames)
        var stall: UInt64 = 0
        var taken = 0
        var hung = false
        var looked = (ticks: UInt64(0), cpu: UInt64(0))
        while true {
            let at = hush_cell_load(cell(.last))
            if at == 0 {
                guard hush_timer_wait(timer) == 1 else { return nil }
                hush_cell_store(cell(.fired), hush_cell_load(cell(.fired)) + 1)
                continue
            }
            if at != stall {
                (stall, taken, hung) = (at, 0, false)
            }
            let due = at + due(after: taken)
            // A signal can end the wait early, so the loop reads the clock again before it samples.
            if mach_absolute_time() < due {
                mach_wait_until(due)
                hush_cell_store(cell(.fired), hush_cell_load(cell(.fired)) + 1)
                continue
            }
            // A thread asleep in its run loop is idle whatever the mode, so a held menu or a framework's private wait is no stall and gets no sample.
            if CFRunLoopIsWaiting(CFRunLoopGetMain()) {
                cover()
                taken += 1
                continue
            }
            let woke = hush_cell_load(cell(.woke))
            let base = looked.ticks >= woke ? looked : (ticks: woke, cpu: hush_cell_load(cell(.wokeCPU)))
            let now = mach_absolute_time()
            let sample = hush_sample(main, frames, Int32(TraceLimits.frames), cell(.last), at)
            if sample.count < 0 { continue }
            taken += 1
            if sample.count > 0 {
                looked = (now, sample.cpu_ns)
                let wall = Tracer.seconds(now - base.ticks) * 1e9
                let cpu = sample.cpu_ns == 0 || wall <= 0 ? nil : min(1, max(0, (Double(sample.cpu_ns) - Double(base.cpu)) / wall))
                let state: TraceEntry.RunState = switch sample.state {
                case 1: .running
                case 2: .waiting
                default: .other
                }
                let began = Tracer.seconds(at)
                Tracer.note(.sample(began: began, after: (Tracer.seconds(now) - began) * 1000, state: state, cpu: cpu,
                                    frames: Array(UnsafeBufferPointer(start: frames, count: Int(sample.count)))), at: Tracer.seconds(now))
            }
            if !hung, now - at >= hang {
                hung = true
                Tracer.saveNow(reason: "hang")
            }
        }
    }
}
