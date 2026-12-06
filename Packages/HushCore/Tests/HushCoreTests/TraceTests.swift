import HushCore
import Testing

@Suite struct TraceTests {
    private func log(_ at: Double, _ text: String = "x") -> TraceEntry { TraceEntry(at: at, what: .log(text)) }
    private func stall(_ ms: Double) -> TraceEntry { TraceEntry(at: 1, what: .stall(began: 0.9, ms: ms, phase: .work)) }

    @Test func theRingKeepsItsEntriesOldestFirstBeforeAndAfterItWraps() {
        var ring = TraceRing(capacity: 3)
        ring.add(log(1))
        ring.add(log(2))
        #expect(ring.since(0).map(\.at) == [1, 2])
        for at in 3...5 { ring.add(log(Double(at))) }
        #expect(ring.since(0).map(\.at) == [3, 4, 5])
        #expect(ring.count == 3)
        ring.add(log(6))
        #expect(ring.since(0).map(\.at) == [4, 5, 6])
    }

    @Test func sinceKeepsTheEntriesFromTheGivenTimeOn() {
        var ring = TraceRing()
        for at in [1.0, 2, 3] { ring.add(log(at)) }
        #expect(ring.since(2).map(\.at) == [2, 3])
        #expect(ring.since(2.5).map(\.at) == [3])
        #expect(ring.since(4).isEmpty)
    }

    @Test func sinceKeepsTheEarlierSamplesOfAStallThatEndsFromTheGivenTimeOn() {
        let sample = { (at: Double, began: Double) in TraceEntry(at: at, what: .sample(began: began, afterMs: 30, state: .running, cpu: 1, frames: [1])) }
        var ring = TraceRing()
        ring.add(sample(1.0, 0.95))
        ring.add(TraceEntry(at: 1.2, what: .stall(began: 0.95, ms: 250, phase: .work)))
        ring.add(sample(1.5, 1.45))
        ring.add(log(1.7))
        ring.add(sample(1.8, 1.78))
        ring.add(sample(2.1, 1.45))
        ring.add(TraceEntry(at: 2.2, what: .stall(began: 1.45, ms: 750, phase: .work)))
        ring.add(log(2.3))
        #expect(ring.since(2).map(\.at) == [1.5, 2.1, 2.2, 2.3])
        #expect(ring.since(0).count == 8)
    }

    @Test func aSampleStaysOnlyWithItsStallOrWithTheStretchStillOpen() {
        let sample = { (at: Double, began: Double) in TraceEntry(at: at, what: .sample(began: began, afterMs: 30, state: .running, cpu: 1, frames: [1])) }
        let entries = [sample(1.03, 1), sample(2.03, 2), TraceEntry(at: 2.1, what: .stall(began: 2, ms: 100, phase: .work)), sample(3.03, 3), log(3.5)]
        #expect(entries.withoutStraySamples(open: 3).map(\.at) == [2.03, 2.1, 3.03, 3.5])
        #expect(entries.withoutStraySamples(open: nil).map(\.at) == [2.03, 2.1, 3.5])
    }

    @Test func theRingKeepsTheNewestMomentItDropped() {
        var ring = TraceRing(capacity: 2)
        ring.add(log(1))
        ring.add(log(2))
        #expect(ring.lostUntil == nil)
        ring.add(log(3))
        #expect(ring.lostUntil == 1)
        ring.add(log(4))
        ring.add(log(3.5))
        #expect(ring.lostUntil == 3)
        ring.add(log(5))
        ring.add(log(6))
        #expect(ring.lostUntil == 4)
    }

    @Test func everyTextInAnEntryIsCutToTheLimitInCharacters() {
        var ring = TraceRing(text: 5)
        ring.add(log(1, "abcdefgh"))
        ring.add(TraceEntry(at: 2, what: .mark("a👍🏽bcdef")))
        ring.add(TraceEntry(at: 3, what: .command("abcdefgh")))
        ring.add(log(4, "abc"))
        ring.add(TraceEntry(at: 5, what: .late(event: "abcdefgh", ms: 60)))
        ring.add(TraceEntry(at: 6, what: .load(id: 1, step: .fail(ms: 9, code: "abcdefgh"))))
        ring.add(TraceEntry(at: 7, what: .process(pid: 4, change: .ended(reason: "abcdefgh"))))
        ring.add(TraceEntry(at: 8, what: .load(id: 1, step: .finish(ms: 9, timing: .init(dom: 3, kind: "abcdefgh")))))
        #expect(ring.since(0).map(\.what) == [
            .log("abcde"), .mark("a👍🏽bcd"), .command("abcde"), .log("abc"), .late(event: "abcde", ms: 60), .load(id: 1, step: .fail(ms: 9, code: "abcde")),
            .process(pid: 4, change: .ended(reason: "abcde")), .load(id: 1, step: .finish(ms: 9, timing: .init(dom: 3, kind: "abcde"))),
        ])
    }

    @Test func aCharacterOfAnyNumberOfMarksCannotCarryMoreBytesThanTheLimitAllows() {
        var ring = TraceRing(text: 5)
        ring.add(log(1, "e" + String(repeating: "\u{301}", count: 100_000)))
        guard case .log(let kept) = ring.since(0)[0].what else { return }
        #expect(kept.utf8.count <= 20)
        #expect(kept.unicodeScalars.first == "e")
    }

    @Test func aLoadsHostIsCutToTheLongestNameDNSAllows() {
        var ring = TraceRing()
        ring.add(TraceEntry(at: 1, what: .load(id: 1, step: .start(place: .tab, host: String(repeating: "a", count: 1_000_000)))))
        ring.add(TraceEntry(at: 2, what: .load(id: 2, step: .start(place: .tab, host: "example.com"))))
        ring.add(TraceEntry(at: 3, what: .load(id: 3, step: .start(place: .private, host: nil))))
        ring.add(TraceEntry(at: 4, what: .load(id: 2, step: .commit(ms: 9, pid: 4, host: String(repeating: "b", count: 1_000_000)))))
        #expect(ring.since(0).map(\.what) == [
            .load(id: 1, step: .start(place: .tab, host: String(repeating: "a", count: 253))), .load(id: 2, step: .start(place: .tab, host: "example.com")),
            .load(id: 3, step: .start(place: .private, host: nil)), .load(id: 2, step: .commit(ms: 9, pid: 4, host: String(repeating: "b", count: 253))),
        ])
    }

    static let addresses: [(String, String)] = [
        ("page opened http://127.0.0.1:56932/opened/medical-records?diagnosis=flu&ssn=123-45-6789#note", "page opened http://127.0.0.1:56932"),
        ("page crashed (crashed) at https://sam:pw@mail.example.com/inbox?search=hunter2#draft-42, WebKit's content process ended",
         "page crashed (crashed) at https://mail.example.com, WebKit's content process ended"),
        ("page opened blob:https://example.com/3f2a-4b1c", "page opened blob:https://example.com"),
        ("page opened https://a.example/go?to=https://b.example/x", "page opened https://a.example"),
        ("page opened data:text/html,%3Ch1%3Esecret%3C/h1%3E", "page opened data:text/html"),
        ("page opened data:;base64,c2VjcmV0", "page opened data:"),
        ("ran JavaScript:alert(document.cookie) there", "ran JavaScript:) there"),
        ("wrote to mailto:someone@example.com, twice", "wrote to mailto:, twice"),
        ("opened file:///Volumes/Work/tax.pdf", "opened file://"),
        ("at http://[::1]:8080/x?y", "at http://[::1]:8080"),
        ("two  spaces (HTTPS://Example.com/Path)  kept", "two  spaces (HTTPS://Example.com)  kept"),
        ("control socket at /Users/sam/Library/Application Support/Hush WebKit/control.sock", "control socket at ~/Library/Application Support/Hush WebKit/control.sock"),
        ("opened file:///Users/sam/Downloads/tax.pdf", "opened file://~"),
    ]

    @Test(arguments: addresses)
    func aLineKeepsOnlyTheSchemeAndHostOfAnAddressAndReadsTheHomeFolderAsATilde(line: String, safe: String) {
        #expect(TraceText.safe(line, home: "/Users/sam") == safe)
    }

    @Test(arguments: [
        "page loaded example.com: shown after 0.12 s, done after 0.40 s",
        "stall: the main thread held 182 ms in SessionStore.write(kept:), while drawing",
        "space 3F2A-11 shows 4 tabs",
        "page opened https://example.com",
        "at http://[::1]:8080, done",
        "about:blank opened in /Users/samantha/elsewhere",
        "",
    ])
    func aLineWithNothingPastAHostStaysAsItIs(line: String) {
        #expect(TraceText.safe(line, home: "/Users/sam") == line)
    }

    @Test func theRingMakesALogLineSafeBeforeItCutsIt() {
        var ring = TraceRing(text: 31, home: "/Users/sam")
        ring.add(log(1, "page opened https://example.com/inbox?search=hunter2 in /Users/sam/x"))
        #expect(ring.since(0).map(\.what) == [.log("page opened https://example.com")])
    }

    @Test func stallsCountInFourBucketsByLength() {
        var ring = TraceRing()
        for ms in [29.9, 30, 49.9, 50, 99.9, 100, 249.9, 250, 4000] { ring.add(stall(ms)) }
        #expect(ring.counts.stalls == [2, 2, 2, 2])
    }

    @Test func lateInputsAndLoadStartsCountAndOtherEntriesDoNot() {
        var ring = TraceRing()
        ring.add(TraceEntry(at: 1, what: .late(event: "keyDown", ms: 141)))
        ring.add(TraceEntry(at: 2, what: .late(event: "scrollWheel", ms: 60)))
        ring.add(TraceEntry(at: 3, what: .load(id: 1, step: .start(place: .tab, host: "example.com"))))
        ring.add(TraceEntry(at: 4, what: .load(id: 1, step: .commit(ms: 200, pid: 4312))))
        ring.add(TraceEntry(at: 5, what: .load(id: 1, step: .finish(ms: 900, timing: nil))))
        ring.add(TraceEntry(at: 6, what: .load(id: 2, step: .fail(ms: 300, code: "NSURLErrorDomain -1003"))))
        ring.add(TraceEntry(at: 7, what: .sample(began: 6.9, afterMs: 30, state: .running, cpu: 1, frames: [1])))
        ring.add(log(8))
        #expect(ring.counts == TraceCounts(stalls: [0, 0, 0, 0], late: 2, loads: 1))
    }

    @Test func countsKeepEverythingSinceLaunchWhileTheRingDropsEntries() {
        var ring = TraceRing(capacity: 2)
        for _ in 0..<5 { ring.add(stall(40)) }
        #expect(ring.count == 2)
        #expect(ring.counts.stalls == [5, 0, 0, 0])
    }
}
