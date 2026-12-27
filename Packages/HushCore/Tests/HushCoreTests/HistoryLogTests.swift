import Foundation
import Testing
import HushCore

@Suite struct HistoryLogTests {
    private let day = Date(timeIntervalSinceReferenceDate: 785_000_000.25)

    private func page(_ url: String, _ title: String = "", visits: Int = 1, typed: Int = 0, at hours: Double = 0) -> VisitedPage {
        VisitedPage(url: url, title: title, visits: visits, typed: typed, last: day.addingTimeInterval(hours * 3600))
    }

    private func data(_ changes: [HistoryChange]) -> Data { HistoryLog.lines(changes) }

    @Test func eachChangeIsOneLineThatReadsBackAsWritten() {
        let tricky = "Quote \" back \\ slash\nnew line\ttab \u{1} bell \u{2028} emoji 🙂 and / slash"
        let changes: [HistoryChange] = [
            .page(page("https://example.com/a?q=\"x\"", tricky, visits: 3, typed: 2, at: 1)),
            .forget("https://example.com/b\\c"),
            .since(.distantPast),
            .since(day),
            .page(page("https://example.com/c", "", visits: 1_000_000, at: -1e6)),
        ]
        let written = data(changes)
        #expect(String(decoding: written, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).count == changes.count + 1)
        #expect(String(decoding: written, as: UTF8.self).hasSuffix("\n"))
        #expect(HistoryLog.read(written) == HistoryLog.Read(changes: changes, keep: written.count))
    }

    @Test func aLineReadsTheSameAsFoundationsOwnEncoding() throws {
        let row = page("https://example.com/é", "Tïtle \u{7f} <b>", visits: 7, typed: 1, at: 0.001)
        let line = String(decoding: HistoryLog.lines([.page(row)]), as: UTF8.self)
        struct Wrapped: Decodable { var page: VisitedPage }
        #expect(try JSONDecoder().decode(Wrapped.self, from: Data(line.utf8)).page == row)
    }

    @Test func anEmptyLogHoldsNothing() {
        #expect(HistoryLog.read(Data()) == HistoryLog.Read(changes: [], keep: 0))
    }

    @Test func aTornLastLineIsDroppedAndTheRestIsKept() {
        let good = data([.page(page("https://example.com/a")), .forget("https://example.com/b")])
        let torn = good + Data(#"{"page":{"url":"https://exa"#.utf8)
        #expect(HistoryLog.read(torn) == HistoryLog.Read(changes: [.page(page("https://example.com/a")), .forget("https://example.com/b")], keep: good.count, torn: true))
        let tornWithNewline = good + Data("{\"page\":\n".utf8)
        #expect(HistoryLog.read(tornWithNewline).torn)
        #expect(HistoryLog.read(tornWithNewline).keep == good.count)
    }

    @Test func aWholeLastLineMissingOnlyItsNewlineIsKept() {
        let full = data([.page(page("https://example.com/a")), .since(day)])
        let cut = full.dropLast()
        #expect(HistoryLog.read(Data(cut)) == HistoryLog.Read(changes: [.page(page("https://example.com/a")), .since(day)], keep: cut.count, unterminated: true))
    }

    @Test func aBadLineBeforeTheLastIsSkippedAndTheLinesAroundItAreKept() {
        let first = data([.page(page("https://example.com/a"))])
        let rest = data([.forget("https://example.com/b")])
        // Two records on one line read as one element each in a joined array, so a line counts as one record or none.
        let doubled = String(decoding: data([.forget("https://example.com/c")]), as: UTF8.self).dropLast() + "," + String(decoding: rest, as: UTF8.self)
        for bad in ["not json\n", "{\"page\":{\"url\":1}}\n", "{}\n", "{\"forget\":\"x\",\"since\":1}\n", "[1,2]\n", doubled] {
            let log = first + Data(bad.utf8) + rest
            #expect(HistoryLog.read(log) == HistoryLog.Read(changes: [.page(page("https://example.com/a")), .forget("https://example.com/b")], keep: log.count, skipped: [2]), "\(bad)")
        }
        let log = Data("bad\n".utf8) + first + Data([0xff, 0xfe, 0x0a]) + Data("bad\n".utf8) + rest
        #expect(HistoryLog.read(log) == HistoryLog.Read(changes: [.page(page("https://example.com/a")), .forget("https://example.com/b")], keep: log.count, skipped: [1, 3, 4]))
    }

    @Test func aLogWithABadLineAndATornTailLosesOnlyThoseTwo() {
        let kept = data([.page(page("https://example.com/a"))]) + Data("bad\n".utf8) + data([.forget("https://example.com/b")])
        let changes: [HistoryChange] = [.page(page("https://example.com/a")), .forget("https://example.com/b")]
        #expect(HistoryLog.read(kept + Data(#"{"page":{"url":"https://exa"#.utf8)) == HistoryLog.Read(changes: changes, keep: kept.count, torn: true, skipped: [2]))
        #expect(HistoryLog.read(kept.dropLast()) == HistoryLog.Read(changes: changes, keep: kept.count - 1, unterminated: true, skipped: [2]))
        // The torn tail ends the log at the bad line before it, which stays for the copy to hold.
        let bad = Data("bad\n".utf8)
        #expect(HistoryLog.read(bad + Data("{".utf8)) == HistoryLog.Read(changes: [], keep: bad.count, torn: true, skipped: [1]))
    }

    @Test func aFileMovedAsideTakesTheFirstNumberNeitherKindHolds() {
        #expect(HistoryAside.free(in: []) == HistoryAside(base: "profile.broken.json", log: "history.broken.jsonl"))
        #expect(HistoryAside.free(in: ["profile.json", "history.broken.jsonl"]) == HistoryAside(base: "profile.broken.2.json", log: "history.broken.2.jsonl"))
        #expect(HistoryAside.free(in: ["history.broken.jsonl", "profile.broken.2.json", "history.broken.4.jsonl"]).log == "history.broken.3.jsonl")
    }

    @Test func onlyTheHistorysOwnAsideFilesCountAsItsOwn() {
        for name in ["profile.broken.json", "history.broken.jsonl", "profile.broken.2.json", "history.broken.17.jsonl"] { #expect(HistoryAside.holds(name), "\(name)") }
        for name in ["profile.json", "history.jsonl", "permissions.broken.json", "profile.broken.x.json", "profile.broken..json", "history.broken.json", "profile.broken.2.jsonl"] {
            #expect(!HistoryAside.holds(name), "\(name)")
        }
    }

    @Test func aPageRecordSetsTheWholeRowAndADeleteRemovesIt() {
        var pages = [page("https://example.com/a", "A"), page("https://example.com/b", "B", at: 5)]
        HistoryLog.apply([.page(page("https://example.com/a", "A2", visits: 4, typed: 1, at: 2)), .page(page("https://example.com/c", "C", at: 1))], to: &pages)
        #expect(pages == [page("https://example.com/a", "A2", visits: 4, typed: 1, at: 2), page("https://example.com/b", "B", at: 5), page("https://example.com/c", "C", at: 1)])
        HistoryLog.apply([.forget("https://example.com/a")], to: &pages)
        #expect(pages.map(\.url) == ["https://example.com/b", "https://example.com/c"])
        HistoryLog.apply([.since(day.addingTimeInterval(3 * 3600))], to: &pages)
        #expect(pages.map(\.url) == ["https://example.com/c"])
    }

    @Test func theIndexNamesTheFirstRowOfARepeatedAddressAsTheReplayDoes() {
        var pages = [page("https://example.com/a", "A"), page("https://example.com/b"), page("https://example.com/a", "again")]
        #expect(HistoryLog.index(pages) == ["https://example.com/a": 0, "https://example.com/b": 1])
        HistoryLog.apply([.page(page("https://example.com/a", "A2"))], to: &pages)
        #expect(pages.map(\.title) == ["A2", "", "again"])
    }

    @Test func theLogPastTheBaseOrAMegabyteAsksForACompaction() {
        #expect(!HistoryLog.compacts(log: 900_000, base: 100))
        #expect(HistoryLog.compacts(log: HistoryLog.floor + 1, base: 100))
        #expect(!HistoryLog.compacts(log: 3_000_000, base: 3_500_000))
        #expect(HistoryLog.compacts(log: 3_500_001, base: 3_500_000))
    }

    @Test func aQuitLeavesALogUpToTheFloorAndFoldsOnePastIt() {
        // A visit's line is 100 to 200 bytes, so 4 KB is a quiet session's few dozen visits.
        #expect(!HistoryLog.quitFolds(log: 0))
        #expect(!HistoryLog.quitFolds(log: 4096))
        #expect(!HistoryLog.quitFolds(log: HistoryLog.quitFloor))
        #expect(HistoryLog.quitFolds(log: HistoryLog.quitFloor + 1))
        #expect(HistoryLog.quitFloor < HistoryLog.floor)
    }

    // The profile's own moves, run on a model of its pages, so the log a run writes can be checked against the pages it ends with.
    private struct Model {
        var pages: [VisitedPage] = []
        var pending = HistoryPending()
        var log: [HistoryChange] = []

        func find(_ url: String) -> VisitedPage? { pages.first { $0.url == url } }

        mutating func visit(_ url: String, title: String, at time: Date, typed: Bool) {
            if let i = pages.firstIndex(where: { $0.url == url }) {
                pages[i].visits += 1
                pages[i].typed += typed ? 1 : 0
                pages[i].last = max(pages[i].last, time)
                if !title.isEmpty { pages[i].title = title }
            } else {
                pages.append(VisitedPage(url: url, title: title, visits: 1, typed: typed ? 1 : 0, last: time))
            }
            pending.touch(url)
        }

        mutating func title(_ url: String, _ title: String) {
            guard let i = pages.firstIndex(where: { $0.url == url }) else { return }
            pages[i].title = title
            pending.touch(url)
        }

        mutating func forget(_ url: String) {
            let now = self
            pending.delete(.forget(url)) { now.find($0) }
            pages.removeAll { $0.url == url }
        }

        mutating func delete(since start: Date) {
            let now = self
            pending.delete(.since(start)) { now.find($0) }
            pages.removeAll { $0.last >= start }
        }

        mutating func flush() {
            let now = self
            log += pending.take { now.find($0) }
        }
    }

    @Test func theLogReplayedOnTheBaseGivesThePagesAndReplayingItTwiceChangesNothing() {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(n))
        }
        for round in 0..<200 {
            var model = Model()
            for i in 0..<5 { model.visit("https://example.com/\(i)", title: "T\(i)", at: day.addingTimeInterval(Double(i) * 60), typed: false) }
            model.flush()
            // The base is what a compaction wrote, so the log starts over from it.
            let base = model.pages
            model.log = []
            var clock = day.addingTimeInterval(3600)
            for _ in 0..<(10 + next(60)) {
                let url = "https://example.com/\(next(9))"
                clock = clock.addingTimeInterval(Double(next(600)))
                switch next(10) {
                case 0: model.forget(url)
                case 1: model.delete(since: clock.addingTimeInterval(-Double(next(4000))))
                case 2, 3: model.title(url, "title \(next(100))")
                case 4: model.flush()
                default: model.visit(url, title: next(3) == 0 ? "" : "page \(next(50))", at: clock.addingTimeInterval(-Double(next(900))), typed: next(4) == 0)
                }
            }
            model.flush()
            var replayed = base
            HistoryLog.apply(model.log, to: &replayed)
            #expect(replayed == model.pages, "round \(round)")
            // A kill between a compaction's rename and its empty replays the old log onto the new base.
            // A delete by time can take a row the new base holds and a later record puts it back at the end, so the rows match but their order may not.
            var again = model.pages
            HistoryLog.apply(model.log, to: &again)
            #expect(again.sorted { $0.url < $1.url } == model.pages.sorted { $0.url < $1.url }, "round \(round)")
            #expect(model.pending.isEmpty)
        }
    }

    @Test func aRowTouchedManyTimesBetweenFlushesWritesOneRecord() {
        var model = Model()
        for _ in 0..<50 { model.visit("https://example.com/a", title: "A", at: day, typed: false) }
        model.visit("https://example.com/b", title: "B", at: day, typed: false)
        model.flush()
        #expect(model.log == [.page(page("https://example.com/a", "A", visits: 50)), .page(page("https://example.com/b", "B"))])
    }

    @Test func aRowTouchedThenForgottenBeforeAFlushWritesItsStateThenTheDelete() {
        var model = Model()
        model.visit("https://example.com/a", title: "A", at: day, typed: false)
        model.forget("https://example.com/a")
        model.flush()
        #expect(model.log == [.page(page("https://example.com/a", "A")), .forget("https://example.com/a")])
    }
}
