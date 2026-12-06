import Foundation
import HushCore
import Testing

@Suite struct HiccupReportTests {
    let now = 1000.0
    let saved = Date(timeIntervalSince1970: 1_796_571_847.677)
    let quiet = HiccupReport.System(load: [2.04, 1.5, 1.0], cores: 12, thermal: "nominal", lowPower: false, hz: 120, up: 5340.24, pages: 14, live: 6)
    let nothing = "Nothing in the last 180 s went over the limits: no stall of 100 ms or more, no late input, no load over 1 s and no failed load."
    let names: [UInt: String] = [
        1: "AppKit -[NSApplication sendEvent:] + 64", 2: "Hush SessionStore.write(kept:) + 120",
        3: "CoreFoundation __CFRunLoopRun + 900", 4: "AppKit -[NSView layout] + 12",
    ]

    private func name(_ address: UInt) -> String { names[address] ?? "?" }

    private func ago(_ seconds: Double, _ what: TraceEntry.What) -> TraceEntry { TraceEntry(at: now - seconds, what: what) }

    private func report(_ entries: [TraceEntry], commit: String? = "b814b3c", system: HiccupReport.System? = nil) -> JSON {
        HiccupReport.json(
            entries: entries, now: now, saved: saved, reason: "asked", commit: commit, system: system ?? quiet,
            counts: TraceCounts(stalls: [12, 4, 2, 0], late: 3, loads: 41), awake: 812.44, name: name)
    }

    private func summary(_ entries: [TraceEntry], system: HiccupReport.System? = nil) -> [String] {
        HiccupReport.summary(entries: entries, now: now, system: system ?? quiet, name: name)
    }

    @Test func theReportOpensWithItsHeaderSystemAndCounts() {
        let json = report([])
        #expect(json["version"] == .number(1))
        #expect(json["saved"] == .string("2026-12-06T15:44:07.677Z"))
        #expect(json["reason"] == .string("asked"))
        #expect(json["commit"] == .string("b814b3c"))
        #expect(json["window"] == .number(180))
        #expect(json["covers"] == .number(180))
        let system: JSON = ["load": [2.0, 1.5, 1.0], "cores": 12, "thermal": "nominal", "lowPower": false, "hz": 120, "up": 5340.2, "pages": 14, "live": 6]
        #expect(json["system"] == system)
        let counts: JSON = ["stalls": ["30": 12, "50": 4, "100": 2, "250": 0], "late": 3, "loads": 41, "awake": 812.4]
        #expect(json["counts"] == counts)
        #expect(json["entries"] == .array([]))
    }

    @Test func nilFieldsAreLeftOut() {
        let bare = HiccupReport.System(load: [1, 1, 1], cores: 8, thermal: "nominal", lowPower: false, hz: nil, up: 10, pages: nil, live: nil)
        let json = report([], commit: nil, system: bare)
        #expect(json["commit"] == Optional<JSON>.none)
        let system: JSON = ["load": [1, 1, 1], "cores": 8, "thermal": "nominal", "lowPower": false, "up": 10]
        #expect(json["system"] == system)
    }

    @Test func theReportKeepsTheWindowWithTimesRelativeToNow() {
        let json = report([ago(181, .log("old")), ago(180, .log("edge")), ago(12.41234, .command("newTab:")), ago(0.0001, .mark("now"))])
        let entries: JSON = [
            ["at": -180, "kind": "log", "text": "edge"],
            ["at": -12.412, "kind": "command", "name": "newTab:"],
            ["at": 0, "kind": "mark", "text": "now"],
        ]
        #expect(json["entries"] == entries)
    }

    @Test func anEntryJustBeforeNowReadsZeroInTheFile() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(report([ago(0.0001, .mark("now"))])["entries"])
        #expect(String(decoding: data, as: UTF8.self) == #"[{"at":0,"kind":"mark","text":"now"}]"#)
    }

    @Test func eachKindWritesItsFieldsRoundedAndLeavesOutNils() {
        let timing = TraceEntry.PageTiming(before: 96.04, server: 71, dom: 640.06, loaded: 990, kind: "navigate")
        let json = report([
            ago(12.2, .late(event: "keyDown", ms: 141.04)),
            ago(9.1, .load(id: 7, step: .start(place: .tab, host: "example.com"))),
            ago(9.0, .load(id: 9, step: .start(place: .private, host: nil))),
            ago(8.9, .load(id: 7, step: .commit(ms: 212.06, pid: 4312))),
            ago(8.8, .load(id: 9, step: .commit(ms: 100, pid: nil))),
            ago(8.7, .load(id: 7, step: .paint(ms: 388))),
            ago(8.0, .load(id: 7, step: .finish(ms: 1104, timing: timing))),
            ago(7.95, .load(id: 9, step: .finish(ms: 500, timing: nil))),
            ago(7.94, .load(id: 10, step: .commit(ms: 1200, pid: 4312, host: "landed.example"))),
            ago(7.93, .load(id: 10, step: .finish(ms: 1210, timing: .init(dom: 1219, kind: "navigate", hidden: true)))),
            ago(7.92, .load(id: 11, step: .finish(ms: 1210, timing: .init(before: 9, server: 1, kind: "navigate", redirects: 1221.04)))),
            ago(7.9, .load(id: 8, step: .fail(ms: 300, code: "NSURLErrorDomain -1003"))),
            ago(7.5, .process(pid: 4312, change: .ended(reason: "it crashed"))),
            ago(7.4, .process(pid: 4400, change: .started)),
            ago(3.0, .log("space general shows 12 pages")),
        ])
        let entries: JSON = [
            ["at": -12.2, "kind": "late", "event": "keyDown", "ms": 141.0],
            ["at": -9.1, "kind": "load", "id": 7, "step": "start", "place": "tab", "host": "example.com"],
            ["at": -9, "kind": "load", "id": 9, "step": "start", "place": "private"],
            ["at": -8.9, "kind": "load", "id": 7, "step": "commit", "ms": 212.1, "pid": 4312],
            ["at": -8.8, "kind": "load", "id": 9, "step": "commit", "ms": 100],
            ["at": -8.7, "kind": "load", "id": 7, "step": "paint", "ms": 388],
            ["at": -8, "kind": "load", "id": 7, "step": "finish", "ms": 1104,
             "timing": ["before": 96.0, "server": 71, "dom": 640.1, "loaded": 990, "kind": "navigate"]],
            ["at": -7.95, "kind": "load", "id": 9, "step": "finish", "ms": 500],
            ["at": -7.94, "kind": "load", "id": 10, "step": "commit", "ms": 1200, "pid": 4312, "host": "landed.example"],
            ["at": -7.93, "kind": "load", "id": 10, "step": "finish", "ms": 1210, "timing": ["dom": 1219, "kind": "navigate", "hidden": true]],
            ["at": -7.92, "kind": "load", "id": 11, "step": "finish", "ms": 1210,
             "timing": ["redirects": 1221, "before": 9, "server": 1, "kind": "navigate"]],
            ["at": -7.9, "kind": "load", "id": 8, "step": "fail", "ms": 300, "code": "NSURLErrorDomain -1003"],
            ["at": -7.5, "kind": "process", "pid": 4312, "change": "ended", "reason": "it crashed"],
            ["at": -7.4, "kind": "process", "pid": 4400, "change": "started"],
            ["at": -3, "kind": "log", "text": "space general shows 12 pages"],
        ]
        #expect(json["entries"] == entries)
    }

    @Test func samplesJoinTheirStallInAfterOrderWithNamedFrames() {
        let began = now - 12.38
        let json = report([
            ago(12.3, .sample(began: began, afterMs: 60.04, state: .waiting, cpu: nil, frames: [2])),
            ago(12.34, .sample(began: began, afterMs: 30.1, state: .running, cpu: 0.968, frames: [1, 2])),
            ago(12.198, .stall(began: began, ms: 182, phase: .work)),
            ago(2, .stall(began: now - 2.1, ms: 100, phase: .drawing)),
        ])
        let entries: JSON = [
            ["at": -12.38, "kind": "stall", "ms": 182, "phase": "work", "samples": [
                ["after": 30.1, "state": "running", "cpu": 0.97,
                 "frames": ["AppKit -[NSApplication sendEvent:] + 64", "Hush SessionStore.write(kept:) + 120"]],
                ["after": 60, "state": "waiting", "frames": ["Hush SessionStore.write(kept:) + 120"]],
            ]],
            ["at": -2.1, "kind": "stall", "ms": 100, "phase": "drawing", "samples": []],
        ]
        #expect(json["entries"] == entries)
    }

    @Test func samplesWithNoStallAreAStallStillRunningAtSaveTime() {
        let began = now - 2.5
        let json = report([
            ago(2.47, .sample(began: began, afterMs: 30, state: .running, cpu: 1, frames: [2])),
            ago(2.44, .sample(began: began, afterMs: 60, state: .running, cpu: 1, frames: [2, 3])),
        ])
        let entries: JSON = [
            ["at": -2.5, "kind": "stall", "ms": 2500, "open": true, "samples": [
                ["after": 30, "state": "running", "cpu": 1, "frames": ["Hush SessionStore.write(kept:) + 120"]],
                ["after": 60, "state": "running", "cpu": 1, "frames": ["Hush SessionStore.write(kept:) + 120", "CoreFoundation __CFRunLoopRun + 900"]],
            ]],
        ]
        #expect(json["entries"] == entries)
    }

    @Test func aStallAppendedAfterALogInsideItComesOutBeforeThatLog() {
        let json = report([
            ago(6, .command("newTab:")),
            ago(5.0, .log("inside")),
            ago(4.9, .stall(began: now - 5.1, ms: 200, phase: .events)),
            ago(4.8, .log("b")),
            ago(4.8, .log("a")),
        ])
        let order = json["entries"]?.array?.map { $0["text"]?.string ?? $0["kind"]?.string ?? "" }
        #expect(order == ["command", "stall", "inside", "b", "a"])
        #expect(json["entries"]?.array?.map { $0["at"]?.number } == [-6, -5.1, -5, -4.8, -4.8])
    }

    @Test func theReportCarriesTheSummary() {
        let entries = [ago(1, .late(event: "keyDown", ms: 141))]
        #expect(report(entries)["summary"] == .array(summary(entries).map(JSON.string)))
    }

    @Test func aQuietWindowSaysNothingWentOverTheLimits() {
        let lines = summary([
            ago(200, .stall(began: now - 200.5, ms: 500, phase: .work)),
            ago(5, .command("newTab:")),
            ago(4, .stall(began: now - 4.1, ms: 99.9, phase: .work)),
            ago(3, .load(id: 1, step: .finish(ms: 1000, timing: nil))),
        ])
        #expect(lines == [nothing])
    }

    @Test func stallsOf100MsOrMoreGiveTheCountTheLongestAndWhereItWas() {
        let lines = summary([
            ago(20, .stall(began: now - 20.2, ms: 120, phase: .events)),
            ago(10.3, .sample(began: now - 10.4, afterMs: 30, state: .running, cpu: 1, frames: [1, 2, 3])),
            ago(10.2, .stall(began: now - 10.4, ms: 182, phase: .work)),
            ago(5, .stall(began: now - 5.05, ms: 50, phase: .work)),
        ])
        #expect(lines == ["2 stalls of 100 ms or more. The longest held the main thread 182 ms in SessionStore.write(kept:)."])
    }

    @Test func aStallIsNamedByWhereMostOfItsSamplesWere() {
        let began = now - 10.4
        let lines = summary([
            ago(10.37, .sample(began: began, afterMs: 30, state: .running, cpu: 1, frames: [4, 1])),
            ago(10.34, .sample(began: began, afterMs: 60, state: .running, cpu: 1, frames: [2, 1])),
            ago(10.31, .sample(began: began, afterMs: 90, state: .running, cpu: 1, frames: [2, 3])),
            ago(10.2, .stall(began: began, ms: 182, phase: .work)),
        ])
        #expect(lines == ["1 stall of 100 ms or more. It held the main thread 182 ms in SessionStore.write(kept:)."])
    }

    @Test func aTieBetweenPlacesGoesToTheEarliestSample() {
        let began = now - 10.4
        let lines = summary([
            ago(10.37, .sample(began: began, afterMs: 30, state: .running, cpu: 1, frames: [4, 1])),
            ago(10.34, .sample(began: began, afterMs: 60, state: .running, cpu: 1, frames: [2, 1])),
            ago(10.2, .stall(began: began, ms: 182, phase: .work)),
        ])
        #expect(lines == ["1 stall of 100 ms or more. It held the main thread 182 ms in AppKit -[NSView layout]."])
    }

    @Test func aStallWithNoHushFrameNamesItsFirstFrame() {
        let lines = summary([
            ago(1.1, .sample(began: now - 1.2, afterMs: 30, state: .running, cpu: nil, frames: [4, 3])),
            ago(1, .stall(began: now - 1.2, ms: 150, phase: .drawing)),
        ])
        #expect(lines == ["1 stall of 100 ms or more. It held the main thread 150 ms in AppKit -[NSView layout], while drawing."])
    }

    @Test func aStallWithNoSampleSaysNoStackWasTaken() {
        let lines = summary([ago(1, .stall(began: now - 1.12, ms: 120, phase: .events))])
        #expect(lines == ["1 stall of 100 ms or more. It held the main thread 120 ms while handling an event, and no stack was taken."])
    }

    @Test func aStallStillRunningSaysSoAndSkipsAnEmptySample() {
        let lines = summary([
            ago(2.47, .sample(began: now - 2.5, afterMs: 30, state: .running, cpu: 1, frames: [])),
            ago(2.44, .sample(began: now - 2.5, afterMs: 60, state: .running, cpu: 1, frames: [2, 3])),
        ])
        #expect(lines == ["1 stall of 100 ms or more. It held the main thread 2500 ms in SessionStore.write(kept:), and still held it when this report was saved."])
    }

    @Test func lateInputsGiveTheCountAndTheWorst() {
        let many = summary([
            ago(3, .late(event: "scrollWheel", ms: 60)),
            ago(2, .late(event: "keyDown", ms: 141.4)),
            ago(1, .late(event: "leftMouseDown", ms: 90)),
        ])
        #expect(many == ["3 inputs came late. The worst was a keyDown handled 141 ms after it was made."])
        let one = summary([ago(3, .late(event: "scrollWheel", ms: 60))])
        #expect(one == ["1 input came late. It was a scrollWheel handled 60 ms after it was made."])
    }

    @Test func theSlowestLoadOverASecondGivesItsHostAndSplit() {
        let lines = summary([
            ago(9, .load(id: 7, step: .start(place: .tab, host: "example.com"))),
            ago(8, .load(id: 8, step: .start(place: .tab, host: "other.org"))),
            ago(7, .load(id: 8, step: .finish(ms: 1500, timing: nil))),
            ago(6, .load(id: 7, step: .finish(ms: 2100, timing: .init(before: 96, server: 1604, dom: 1800, loaded: 2000, kind: "navigate")))),
        ])
        #expect(lines == ["example.com took 2.10 s to load: 0.10 s before the request left, 1.60 s waiting for the server."])
    }

    @Test func aLoadWithNoKnownHostIsAPageAndItsSplitHasOnlyWhatWasMeasured() {
        #expect(summary([ago(7, .load(id: 3, step: .finish(ms: 1500, timing: nil)))]) == ["A page took 1.50 s to load."])
        let partial = summary([
            ago(8, .load(id: 4, step: .start(place: .little, host: nil))),
            ago(7, .load(id: 4, step: .finish(ms: 1200, timing: .init(server: 900)))),
        ])
        #expect(partial == ["A page took 1.20 s to load: 0.90 s waiting for the server."])
    }

    @Test func aRedirectOnOneHostIsNamedAsItsOwnPartBeforeTheRest() {
        let lines = summary([
            ago(9, .load(id: 5, step: .start(place: .tab, host: "127.0.0.1"))),
            ago(7, .load(id: 5, step: .finish(ms: 1210, timing: .init(before: 1, server: 2, dom: 1250, kind: "navigate", redirects: 1200)))),
        ])
        #expect(lines == ["127.0.0.1 took 1.21 s to load: 1.20 s in redirects, 0.00 s before the request left, 0.00 s waiting for the server."])
    }

    @Test func aHiddenSplitNamesTheLandingHostAndTheTimeToTheCommit() {
        let lines = summary([
            ago(9, .load(id: 6, step: .start(place: .tab, host: "localhost"))),
            ago(7.8, .load(id: 6, step: .commit(ms: 1200, pid: 4312, host: "127.0.0.1"))),
            ago(7.7, .load(id: 6, step: .finish(ms: 1210, timing: .init(dom: 1219, loaded: 1220, kind: "navigate", hidden: true)))),
        ])
        #expect(lines == [
            "127.0.0.1 took 1.21 s to load after a redirect from localhost: 1.20 s until the page committed. "
                + "The page hides how that time splits after a redirect to another scheme, host or port.",
        ])
    }

    @Test func aHiddenSplitWithNoHostOrNoCommitSaysOnlyWhatHushMeasured() {
        let unnamed = summary([
            ago(9, .load(id: 6, step: .start(place: .private, host: nil))),
            ago(7.8, .load(id: 6, step: .commit(ms: 1200, pid: 4312))),
            ago(7.7, .load(id: 6, step: .finish(ms: 1210, timing: .init(dom: 1219, kind: "navigate", hidden: true)))),
        ])
        #expect(unnamed == ["A page took 1.21 s to load: 1.20 s until the page committed. The page hides how that time splits after a redirect to another scheme, host or port."])
        let uncommitted = summary([ago(7.7, .load(id: 6, step: .finish(ms: 1210, timing: .init(kind: "navigate", hidden: true))))])
        #expect(uncommitted == ["A page took 1.21 s to load. The page hides how that time splits after a redirect to another scheme, host or port."])
    }

    @Test func aRedirectToAnotherHostThatShowsItsSplitNamesBothHosts() {
        let lines = summary([
            ago(9, .load(id: 6, step: .start(place: .tab, host: "example.com"))),
            ago(7.8, .load(id: 6, step: .commit(ms: 1200, pid: 4312, host: "www.example.com"))),
            ago(7.7, .load(id: 6, step: .finish(ms: 1500, timing: .init(before: 5, server: 900, kind: "navigate", redirects: 300)))),
        ])
        #expect(lines == [
            "www.example.com took 1.50 s to load after a redirect from example.com: 0.30 s in redirects, 0.01 s before the request left, 0.90 s waiting for the server.",
        ])
    }

    @Test func failedLoadsGiveTheCount() {
        let fail = TraceEntry.What.load(id: 1, step: .fail(ms: 300, code: "NSURLErrorDomain -1003"))
        #expect(summary([ago(2, fail), ago(1, fail)]) == ["2 loads failed."])
        #expect(summary([ago(1, fail)]) == ["1 load failed."])
    }

    @Test func theSystemSpeaksOnlyWhenItExplainsSomething() {
        var busy = quiet
        busy.load = [13.5, 18.6, 13.7]
        var even = quiet
        even.load = [12, 1, 1]
        var hot = quiet
        hot.thermal = "serious"
        var saver = quiet
        saver.lowPower = true
        #expect(summary([], system: busy) == ["The Mac was busy: load 13.5 on 12 cores.", nothing])
        #expect(summary([], system: even) == [nothing])
        #expect(summary([], system: hot) == ["The Mac's thermal state was serious, so macOS may have slowed Hush down.", nothing])
        #expect(summary([], system: saver) == ["Low Power Mode was on, so the Mac ran slower than usual.", nothing])
    }

    @Test func theSentencesComeInTheirOrder() {
        var system = quiet
        system.load = [13.5, 18.6, 13.7]
        let lines = summary([
            ago(9, .load(id: 1, step: .fail(ms: 300, code: "NSURLErrorDomain -1003"))),
            ago(8, .load(id: 2, step: .finish(ms: 1500, timing: nil))),
            ago(7, .late(event: "keyDown", ms: 141)),
            ago(6, .stall(began: now - 6.2, ms: 182, phase: .work)),
        ], system: system)
        #expect(lines == [
            "1 stall of 100 ms or more. It held the main thread 182 ms, and no stack was taken.",
            "1 input came late. It was a keyDown handled 141 ms after it was made.",
            "A page took 1.50 s to load.",
            "1 load failed.",
            "The Mac was busy: load 13.5 on 12 cores.",
        ])
    }

    @Test func theLogLineSaysHowLongWhereAndWhatTheThreadWasDoing() {
        let frames = ["AppKit -[NSView layout] + 12", "Hush SessionStore.write(kept:) + 120"]
        #expect(HiccupReport.line(ms: 182.4, phase: .drawing, samples: [frames]) == "stall: the main thread held 182 ms in SessionStore.write(kept:), while drawing")
        #expect(HiccupReport.line(ms: 120, phase: .events, samples: []) == "stall: the main thread held 120 ms while handling an event, and no stack was taken")
    }

    @Test func aPlaceSkipsTheFramesTheCompilerMade() {
        let frames = [
            "libswiftCore.dylib swift_getTypeByMangledName + 300", "Hush + 11165000", "Hush type metadata accessor for HushCore.SessionPage + 12",
            "Hush AppController.init(options:) + 880", "Hush main + 40",
        ]
        #expect(HiccupReport.line(ms: 135, phase: .work, samples: [frames]) == "stall: the main thread held 135 ms in AppController.init(options:)")
        let made = ["libswiftCore.dylib swift_getTypeByMangledName + 300", "Hush type metadata accessor for HushCore.SessionPage + 12"]
        #expect(HiccupReport.line(ms: 135, phase: .work, samples: [made]) == "stall: the main thread held 135 ms in libswiftCore.dylib swift_getTypeByMangledName")
    }

    static let runLoop = [
        "CoreFoundation __CFRunLoopRun + 1048", "CoreFoundation _CFRunLoopRunSpecificWithOptions + 536", "HIToolbox RunCurrentEventLoopInMode + 320",
        "AppKit -[NSApplication run] + 396", "Hush HushEngine.boot() + 6896", "Hush AppController.start() + 1908", "dyld start + 6652",
    ]

    @Test func aStallIsPlacedAboveTheInnermostRunLoop() {
        let committing = ["QuartzCore CA::Transaction::commit() + 332", "CoreFoundation __CFRunLoopDoObservers + 548"] + Self.runLoop
        #expect(HiccupReport.line(ms: 300, phase: .drawing, samples: [committing, committing])
            == "stall: the main thread held 300 ms in QuartzCore CA::Transaction::commit(), while drawing")
        let mine = ["libsystem_kernel.dylib mach_absolute_time + 8", "Hush static Tracer.debugStall(ms:wait:) + 120", "CoreFoundation __CFRunLoopDoSources0 + 332"] + Self.runLoop
        #expect(HiccupReport.line(ms: 300, phase: .work, samples: [mine]) == "stall: the main thread held 300 ms in static Tracer.debugStall(ms:wait:)")
        let modal = ["AppKit -[NSView layout] + 12", "CoreFoundation CFRunLoopRunSpecific + 572", "Hush Sheet.runModal() + 40"] + Self.runLoop
        #expect(HiccupReport.line(ms: 300, phase: .work, samples: [modal]) == "stall: the main thread held 300 ms in AppKit -[NSView layout]")
        let unnamed = ["WebKit + 4096", "0x10"] + Self.runLoop
        #expect(HiccupReport.line(ms: 300, phase: .work, samples: [unnamed]) == "stall: the main thread held 300 ms in WebKit")
        #expect(HiccupReport.line(ms: 300, phase: .work, samples: [Self.runLoop]) == "stall: the main thread held 300 ms in CoreFoundation __CFRunLoopRun")
    }

    @Test func aRingThatDroppedEntriesInsideTheWindowSaysHowFarBackTheReportReaches() {
        let filled = "The trace filled up, so this report reaches back only 65 s."
        let json = HiccupReport.json(entries: [], now: now, saved: saved, reason: "asked", commit: nil, lostUntil: now - 65.43, system: quiet,
                                     counts: TraceCounts(stalls: [0, 0, 0, 1]), awake: 1, name: name)
        #expect(json["covers"] == .number(65.4))
        #expect(json["summary"] == [
            "Nothing in the last 65 s went over the limits: no stall of 100 ms or more, no late input, no load over 1 s and no failed load.", .string(filled),
        ])
        let stall = [ago(10, .stall(began: now - 10.2, ms: 182, phase: .work))]
        #expect(HiccupReport.summary(entries: stall, now: now, lostUntil: now - 65.43, system: quiet, name: name)
            == ["1 stall of 100 ms or more. It held the main thread 182 ms, and no stack was taken.", filled])
        let older = HiccupReport.json(entries: [], now: now, saved: saved, reason: "asked", commit: nil, lostUntil: now - 180.5, system: quiet,
                                      counts: TraceCounts(), awake: 1, name: name)
        #expect(older["covers"] == .number(180))
        #expect(older["summary"] == [.string(nothing)])
    }

    @Test func aStallThatEndsInsideTheWindowKeepsTheSamplesTakenBeforeItsStart() {
        let began = now - 180.2
        let entries = [
            ago(181.1, .sample(began: now - 181.2, afterMs: 30, state: .running, cpu: 1, frames: [2])),
            ago(180.9, .stall(began: now - 181.2, ms: 300, phase: .work)),
            ago(180.17, .sample(began: began, afterMs: 30, state: .running, cpu: 1, frames: [4])),
            ago(180.14, .sample(began: began, afterMs: 60, state: .running, cpu: 1, frames: [4])),
            ago(179.9, .sample(began: began, afterMs: 300, state: .running, cpu: 1, frames: [2])),
            ago(179.8, .stall(began: began, ms: 400, phase: .work)),
        ]
        let stall: JSON = [
            ["at": -180.2, "kind": "stall", "ms": 400, "phase": "work", "samples": [
                ["after": 30, "state": "running", "cpu": 1, "frames": ["AppKit -[NSView layout] + 12"]],
                ["after": 60, "state": "running", "cpu": 1, "frames": ["AppKit -[NSView layout] + 12"]],
                ["after": 300, "state": "running", "cpu": 1, "frames": ["Hush SessionStore.write(kept:) + 120"]],
            ]],
        ]
        #expect(report(entries)["entries"] == stall)
        #expect(summary(entries) == ["1 stall of 100 ms or more. It held the main thread 400 ms in AppKit -[NSView layout]."])
    }

    @Test func theFileNameIsTheLocalTimeAndTheReason() throws {
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let utc = try #require(TimeZone(identifier: "UTC"))
        #expect(HiccupReport.fileName(saved: saved, reason: "asked", zone: newYork) == "20261206-104407-asked.json")
        #expect(HiccupReport.fileName(saved: saved, reason: "stall", zone: utc) == "20261206-154407-stall.json")
    }

    private func file(_ name: String, _ minute: Double) -> (name: String, saved: Date) { (name, saved + minute * 60) }

    @Test func staleNamesTheOldestReportsPastTheKeepAndIgnoresOtherFiles() {
        let files = [
            file("20261203-090000-stall.json", 3), file("notes.txt", 0), file("20261201-090000-late.json", 1), file(".DS_Store", 0),
            file("20261204-120000-late.json.tmp", 0), file("2026120-090000-asked.json", 0), file("20261202-090000-hang.json", 2), file("20261204-090000-stall.json", 4),
        ]
        let new = "20261204-090000-stall.json"
        #expect(HiccupReport.stale(files, new: new, keep: 3) == ["20261201-090000-late.json"])
        #expect(HiccupReport.stale(files, new: new, keep: 1) == ["20261201-090000-late.json", "20261202-090000-hang.json", "20261203-090000-stall.json"])
        #expect(HiccupReport.stale(files, new: new).isEmpty)
    }

    @Test func staleGoesByWhenAFileWasSavedAndNeverNamesTheReportJustSaved() {
        let later = (0..<30).map { file("20261206-2359\(String(format: "%02d", $0))-stall.json", Double($0)) }
        let west = "20261206-140000-debug.json"
        #expect(HiccupReport.stale(later + [file(west, 40)], new: west) == ["20261206-235900-stall.json"])
        #expect(HiccupReport.stale(later + [file(west, -40)], new: west) == ["20261206-235900-stall.json"])
    }

    @Test func theReportsTheUserAskedForAreKeptApartFromTheOnesHushSavedByItself() {
        let asked = [file("20261201-090000-asked.json", 1), file("20261201-100000-asked.json", 2)]
        let own = (0..<4).map { file("20261205-00000\($0)-hang.json", 10 + Double($0)) }
        #expect(HiccupReport.stale(asked + own, new: "20261205-000003-hang.json", keep: 3) == ["20261205-000000-hang.json"])
        #expect(HiccupReport.stale(asked + own, new: "20261201-100000-asked.json", keep: 1) == ["20261201-090000-asked.json", "20261205-000000-hang.json", "20261205-000001-hang.json", "20261205-000002-hang.json"])
    }

    @Test func lateMsAnswersOnlyARealLateInput() {
        #expect(HiccupReport.lateMs(made: 1.0, handled: 1.0499) == nil)
        #expect(HiccupReport.lateMs(made: 1.0, handled: 1.05).map { abs($0 - 50) < 1e-9 } == true)
        #expect(HiccupReport.lateMs(made: 1.0, handled: 31.0) == 30000)
        #expect(HiccupReport.lateMs(made: 1.0, handled: 31.001) == nil)
        #expect(HiccupReport.lateMs(made: 2.0, handled: 1.0) == nil)
        #expect(HiccupReport.lateMs(made: 0, handled: 5000) == nil)
    }

    @Test func savesAreDueForALongHiccupAndThenWaitOutTheGap() {
        var saves = HiccupSaves()
        let due = [
            saves.due(ms: 399.9, at: 10), saves.due(ms: 400, at: 10),
            saves.due(ms: 5000, at: 609.9), saves.due(ms: 400, at: 610),
        ]
        #expect(due == [false, true, false, true])
    }
}
