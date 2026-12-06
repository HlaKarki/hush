import Darwin
import Foundation
import HushSample
import Synchronization
import Testing

@Suite struct SampleTests {
    @Test func aParkedThreadAnswersItsStackAsWaiting() throws {
        let worker = Worker.start(parkInSemaphoreWait)
        defer { #expect(worker.finish()) }
        #expect(settles { sample(worker.port).result.state == HUSH_RUN_WAITING })

        let (result, frames) = sample(worker.port)

        #expect(result.count >= 3)
        #expect(result.state == HUSH_RUN_WAITING)
        #expect(frames.allSatisfy { $0 != 0 && $0 <= userAddressMax })
        #expect(symbols(frames).contains { $0.contains("parkInSemaphoreWait") })
    }

    @Test func aSpinningThreadAnswersItsStackAsRunningAndItsCPUTimeGrows() {
        let worker = Worker.start(spinUntilStopped)
        defer { #expect(worker.finish()) }
        #expect(settles { worker.ticks > 0 })

        let startedAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let (first, frames) = sample(worker.port)
        usleep(20_000)
        let (second, _) = sample(worker.port)
        let elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - startedAt

        #expect(first.state == HUSH_RUN_RUNNING)
        #expect(first.count >= 2)
        #expect(symbols(frames).contains { $0.contains("spinUntilStopped") })
        #expect(first.cpu_ns > 0)
        #expect(second.cpu_ns >= first.cpu_ns + 2_000_000)
        #expect(second.cpu_ns - first.cpu_ns <= elapsed + 2_000_000)
    }

    @Test func aCellThatMovedOnSkipsTheStackAndTheThreadKeepsRunning() {
        let worker = Worker.start(spinUntilStopped)
        defer { #expect(worker.finish()) }
        #expect(settles { worker.ticks > 0 })
        let cell = UnsafeMutablePointer<hush_cell_t>.allocate(capacity: 1)
        defer { cell.deallocate() }
        cell.initialize(to: hush_cell_t())
        hush_cell_store(cell, 7)

        let moved = sample(worker.port, still: cell, expect: 8)
        let afterSample = worker.ticks

        #expect(moved.result.count == -1)
        #expect(moved.frames.isEmpty)
        #expect(settles { worker.ticks > afterSample })
        #expect(sample(worker.port, still: cell, expect: 7).result.count >= 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func samplingAThreadThatAllocatesAndLocksNeverDeadlocks() {
        let worker = Worker.start(churn)
        #expect(settles { worker.ticks > 0 })
        let ticksBefore = worker.ticks
        let sampler = Worker.start { me in
            var frames = [UInt](repeating: 0, count: 64)
            var kept: [[UInt]] = []
            let end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 300_000_000
            while clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < end {
                let result = frames.withUnsafeMutableBufferPointer { hush_sample(worker.port, $0.baseAddress, 64, nil, 0) }
                if result.count > 0 { me.tick() }
                kept.append(Array(frames.prefix(Int(max(result.count, 0)))))
                if kept.count > 64 { kept = [] }
            }
        }

        let samplerEnded = sampler.join(within: 5)
        if !samplerEnded {
            worker.unstick()
            _ = sampler.join(within: 5)
        }
        let ticksAtEnd = worker.ticks

        #expect(samplerEnded)
        #expect(sampler.ticks >= 200)
        #expect(ticksAtEnd - ticksBefore >= 100)
        #expect(settles { worker.ticks > ticksAtEnd })
        #expect(worker.finish())
    }

    @Test func samplingTheCallingThreadAnswersNothingAndReturns() {
        let worker = Worker.start { me in
            var frames = [UInt](repeating: 0, count: 8)
            let result = frames.withUnsafeMutableBufferPointer { hush_sample(me.port, $0.baseAddress, 8, nil, 0) }
            me.record(Int(result.count))
        }
        #expect(worker.join(within: 2))
        #expect(worker.recorded == 0)
    }

    @Test func aDeadOrInvalidThreadPortAnswersNothing() {
        let worker = Worker.start { me in me.record(Int(mach_thread_self())) }
        #expect(worker.join(within: 2))
        let dead = thread_act_t(worker.recorded)
        defer { mach_port_deallocate(mach_task_self_, dead) }
        #expect(settles { !threadIsAlive(dead) })

        var gone: mach_port_name_t = 0
        mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &gone)
        mach_port_mod_refs(mach_task_self_, gone, MACH_PORT_RIGHT_RECEIVE, -1)

        for port in [dead, thread_act_t(0), gone, mach_task_self_] {
            let (result, frames) = sample(port)
            #expect(result.count == 0)
            #expect(frames.isEmpty)
        }
        #expect(sample(dead).result.state == HUSH_RUN_OTHER)
        #expect(sample(dead).result.cpu_ns == 0)
    }

    @Test func maxBoundsTheFramesWritten() {
        let worker = Worker.start(parkInSemaphoreWait)
        defer { #expect(worker.finish()) }
        #expect(settles { sample(worker.port).result.state == HUSH_RUN_WAITING })

        for limit in [0, 1, 2] {
            var frames = [UInt](repeating: 0xAAAA, count: 8)
            let result = frames.withUnsafeMutableBufferPointer { hush_sample(worker.port, $0.baseAddress, Int32(limit), nil, 0) }
            #expect(Int(result.count) == limit)
            #expect(frames[limit...].allSatisfy { $0 == 0xAAAA })
        }
    }

    @Test func aWalkFollowsAChainOfFrameRecordsToItsEnd() {
        withRecords(5) { records in
            for index in 0..<5 {
                records.link(index, to: index + 1 < 5 ? records.address(index + 1) : 0, returning: 0x1_0000_1000 + UInt(index) * 0x10)
            }
            #expect(walk(records.address(0)) == (0..<5).map { 0x1_0000_1000 + UInt($0) * 0x10 })
            #expect(walk(records.address(0), max: 3) == [0x1_0000_1000, 0x1_0000_1010, 0x1_0000_1020])
            #expect(walk(records.address(0), max: 0) == [])
        }
    }

    @Test func aWalkStopsAtACycle() {
        withRecords(4) { records in
            records.link(0, to: records.address(1), returning: 0xA0)
            records.link(1, to: records.address(2), returning: 0xA1)
            records.link(2, to: records.address(1), returning: 0xA2)
            records.link(3, to: 0, returning: 0xA3)
            #expect(walk(records.address(0)) == [0xA0, 0xA1, 0xA2])

            records.link(0, to: records.address(0), returning: 0xB0)
            #expect(walk(records.address(0)) == [0xB0])
        }
    }

    @Test func aWalkStripsPointerAuthenticationAndFollowsAnAsyncFrame() {
        withRecords(3) { records in
            records.link(0, to: records.address(1) | (1 << 60), returning: 0x002B_0001_0000_1000)
            records.link(1, to: records.address(2), returning: 0x8045_0001_0000_2000)
            records.link(2, to: 0, returning: 0x0000_0001_0000_3000)
            #expect(walk(records.address(0)) == [0x1_0000_1000, 0x1_0000_2000, 0x1_0000_3000])
        }
    }

    @Test func aWalkFromABadFramePointerAnswersNothing() {
        withRecords(3) { records in
            records.link(0, to: records.address(1), returning: 0xA0)
            records.link(1, to: records.address(2), returning: 0xA1)
            records.link(2, to: 0, returning: 0xA2)
            #expect(walk(records.address(0) + 1) == [])
            #expect(walk(records.address(0) + 8) == [])
        }

        let guarded = mmap(nil, Int(getpagesize()), PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0)
        defer { munmap(guarded, Int(getpagesize())) }

        for fp: UInt in [0, 0x10, 0x1_0000, 0xFFFF_FFF0, 0x7FFF_FFFF_FFF0, UInt(bitPattern: guarded), 0xFFFF_FFFF_FFFF_FFF0] {
            #expect(walk(fp) == [])
        }
    }

    @Test func aWalkEndsWhereTheChainLeadsIntoUnreadableMemory() throws {
        let size = Int(getpagesize())
        let pages = try #require(mmap(nil, size * 2, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0))
        defer { munmap(pages, size * 2) }
        try #require(mprotect(pages + size, size, PROT_NONE) == 0)
        let last = Records(words: (pages + size - 16).assumingMemoryBound(to: UInt.self))

        last.link(0, to: last.address(0) + 16, returning: 0xA0)

        #expect(walk(last.address(0)) == [0xA0])
    }
}

private let userAddressMax: UInt = 0x0000_7FFF_FFFF_FFFF

final class Worker: Sendable {
    private let stop = Atomic<Bool>(false)
    private let progress = Atomic<Int>(0)
    private let value = Atomic<Int>(Int.min)
    private let portCell = Atomic<UInt32>(0)
    private let started = DispatchSemaphore(value: 0)
    private let ended = DispatchSemaphore(value: 0)
    let park = DispatchSemaphore(value: 0)

    var port: thread_act_t { portCell.load(ordering: .acquiring) }
    var stopped: Bool { stop.load(ordering: .relaxed) }
    var ticks: Int { progress.load(ordering: .relaxed) }
    var recorded: Int { value.load(ordering: .acquiring) }

    func tick() { progress.wrappingAdd(1, ordering: .relaxed) }
    func record(_ number: Int) { value.store(number, ordering: .releasing) }

    static func start(_ body: @escaping @Sendable (Worker) -> Void) -> Worker {
        let worker = Worker()
        let thread = Thread {
            worker.portCell.store(pthread_mach_thread_np(pthread_self()), ordering: .releasing)
            worker.started.signal()
            body(worker)
            worker.ended.signal()
        }
        thread.start()
        worker.started.wait()
        return worker
    }

    func join(within seconds: Double) -> Bool {
        if ended.wait(timeout: .now() + seconds) == .success { return true }
        unstick()
        _ = ended.wait(timeout: .now() + seconds)
        return false
    }

    func finish() -> Bool {
        stop.store(true, ordering: .relaxed)
        park.signal()
        return join(within: 2)
    }

    func unstick() {
        while thread_resume(port) == KERN_SUCCESS {}
    }
}

@inline(never) func parkInSemaphoreWait(_ worker: Worker) {
    worker.park.wait()
    worker.tick()
}

@inline(never) func spinUntilStopped(_ worker: Worker) {
    while !worker.stopped { worker.tick() }
}

func churn(_ worker: Worker) {
    let lock = NSLock()
    let sizes = [16, 256, 4096, 65536, 1 << 20]
    var text = ""
    var round = 0
    while !worker.stopped {
        let block = malloc(sizes[round % sizes.count])!
        block.storeBytes(of: UInt8(truncatingIfNeeded: round), as: UInt8.self)
        free(block)
        lock.lock()
        text.append("round \(round) ")
        if text.utf8.count > 4096 { text = "" }
        lock.unlock()
        worker.tick()
        round += 1
    }
}

func sample(_ port: thread_act_t, still: UnsafePointer<hush_cell_t>? = nil, expect: UInt64 = 0) -> (result: hush_sample_t, frames: [UInt]) {
    var frames = [UInt](repeating: 0, count: 128)
    let result = frames.withUnsafeMutableBufferPointer { hush_sample(port, $0.baseAddress, 128, still, expect) }
    return (result, Array(frames.prefix(Int(max(result.count, 0)))))
}

func walk(_ fp: UInt, max: Int = 16) -> [UInt] {
    var frames = [UInt](repeating: 0, count: 32)
    let count = frames.withUnsafeMutableBufferPointer { hush_walk(fp, $0.baseAddress, Int32(max)) }
    #expect(frames[Int(count)...].allSatisfy { $0 == 0 })
    return Array(frames.prefix(Int(count)))
}

func symbols(_ frames: [UInt]) -> [String] {
    frames.compactMap { address in
        var info = Dl_info()
        guard dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0, let name = info.dli_sname else { return nil }
        return String(cString: name)
    }
}

func threadIsAlive(_ port: thread_act_t) -> Bool {
    var info = thread_basic_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
    return withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
    } == KERN_SUCCESS
}

func settles(within seconds: Double = 1, _ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return true }
        usleep(1_000)
    }
    return condition()
}

struct Records {
    let words: UnsafeMutablePointer<UInt>

    func address(_ index: Int) -> UInt { UInt(bitPattern: words + 2 * index) }

    func link(_ index: Int, to fp: UInt, returning lr: UInt) {
        words[2 * index] = fp
        words[2 * index + 1] = lr
    }
}

func withRecords(_ count: Int, _ body: (Records) -> Void) {
    let raw = UnsafeMutableRawPointer.allocate(byteCount: count * 16, alignment: 16)
    defer { raw.deallocate() }
    let words = raw.initializeMemory(as: UInt.self, repeating: 0, count: count * 2)
    body(Records(words: words))
}
