import Darwin
import HushSample
import Synchronization
import Testing

@Suite struct TimerTests {
    @Test func anArmedTimerLeftAloneFiresOnceAtItsDeadline() throws {
        let timer = try #require(KernelTimer.make())
        defer { timer.close() }

        let deadline = mach_absolute_time() + ticks(milliseconds: 20)
        hush_timer_arm(timer.descriptor, deadline)

        try #require(settles { timer.waiter.ticks == 1 })
        let late = Int64(timer.waiter.recorded) - Int64(deadline)
        #expect(late >= 0)
        #expect(late <= Int64(ticks(milliseconds: 10)))
        usleep(30_000)
        #expect(timer.waiter.ticks == 1)
    }

    @Test func aCancelledTimerNeverFires() throws {
        let timer = try #require(KernelTimer.make())
        defer { timer.close() }

        hush_timer_cancel(timer.descriptor)
        hush_timer_arm(timer.descriptor, mach_absolute_time() + ticks(milliseconds: 20))
        hush_timer_cancel(timer.descriptor)
        hush_timer_cancel(timer.descriptor)
        usleep(60_000)

        #expect(timer.waiter.ticks == 0)
        hush_timer_arm(timer.descriptor, mach_absolute_time() + ticks(milliseconds: 5))
        #expect(settles { timer.waiter.ticks == 1 })
    }

    @Test func tenThousandArmsEachCancelledNeverFireAndALaterArmStillDoes() throws {
        let timer = try #require(KernelTimer.make())
        defer { timer.close() }

        for _ in 0..<10_000 {
            hush_timer_arm(timer.descriptor, mach_absolute_time() + ticks(milliseconds: 30))
            hush_timer_cancel(timer.descriptor)
        }
        usleep(45_000)

        #expect(timer.waiter.ticks == 0)
        hush_timer_arm(timer.descriptor, mach_absolute_time() + ticks(milliseconds: 5))
        #expect(settles { timer.waiter.ticks == 1 })
        usleep(20_000)
        #expect(timer.waiter.ticks == 1)
    }

    @Test func anotherArmReplacesThePendingDeadline() throws {
        let timer = try #require(KernelTimer.make())
        defer { timer.close() }

        hush_timer_arm(timer.descriptor, mach_absolute_time() + ticks(milliseconds: 15))
        let later = mach_absolute_time() + ticks(milliseconds: 40)
        hush_timer_arm(timer.descriptor, later)

        try #require(settles { timer.waiter.ticks >= 1 })
        #expect(Int64(timer.waiter.recorded) - Int64(later) >= 0)
        usleep(20_000)
        #expect(timer.waiter.ticks == 1)

        let armedAt = mach_absolute_time()
        hush_timer_arm(timer.descriptor, armedAt + ticks(milliseconds: 300))
        hush_timer_arm(timer.descriptor, armedAt + ticks(milliseconds: 10))

        try #require(settles { timer.waiter.ticks == 2 })
        #expect(Int64(timer.waiter.recorded) - Int64(armedAt) < Int64(ticks(milliseconds: 100)))
    }

    @Test func closingTheDescriptorReleasesAWaiter() throws {
        let timer = try #require(KernelTimer.make())
        #expect(settles { sample(timer.waiter.port).result.state == HUSH_RUN_WAITING })

        Darwin.close(timer.descriptor)

        #expect(timer.waiter.join(within: 1))
        #expect(timer.waiter.ticks == 0)
        #expect(hush_timer_wait(-1) == 0)
    }

    @Test func aSignalDoesNotEndTheWait() throws {
        var action = sigaction()
        action.__sigaction_u.__sa_handler = { _ in signalsHandled.wrappingAdd(1, ordering: .relaxed) }
        sigaction(SIGUSR1, &action, nil)
        let timer = try #require(KernelTimer.make(unblocking: SIGUSR1))
        defer { timer.close() }
        #expect(settles { sample(timer.waiter.port).result.state == HUSH_RUN_WAITING })

        pthread_kill(try #require(pthread_from_mach_thread_np(timer.waiter.port)), SIGUSR1)
        #expect(settles { signalsHandled.load(ordering: .relaxed) > 0 })
        usleep(10_000)
        #expect(timer.waiter.ticks == 0)
        hush_timer_arm(timer.descriptor, mach_absolute_time())

        #expect(settles { timer.waiter.ticks == 1 })
    }
}

struct KernelTimer {
    let descriptor: Int32
    let waiter: Worker

    static func make(unblocking signal: Int32? = nil) -> KernelTimer? {
        let descriptor = hush_timer_make()
        guard descriptor >= 0 else { return nil }
        let waiter = Worker.start { me in
            if let signal {
                var set = sigset_t(1 << (signal - 1))
                pthread_sigmask(SIG_UNBLOCK, &set, nil)
            }
            while hush_timer_wait(descriptor) == 1 {
                me.record(Int(mach_absolute_time()))
                me.tick()
            }
        }
        return KernelTimer(descriptor: descriptor, waiter: waiter)
    }

    func close() {
        Darwin.close(descriptor)
        #expect(waiter.join(within: 1))
    }
}

private let signalsHandled = Atomic<Int>(0)

private let timebase: mach_timebase_info_data_t = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return info
}()

func ticks(milliseconds: UInt64) -> UInt64 {
    milliseconds * 1_000_000 * UInt64(timebase.denom) / UInt64(timebase.numer)
}
