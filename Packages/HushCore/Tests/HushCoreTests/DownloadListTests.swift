import Testing
import HushCore

@Suite struct DownloadListTests {
    @Test func rowsRunNewestFirstAndTheCapDropsTheOldestFinishedRowButNeverARunningOne() {
        var list = DownloadList()
        list.update(id: "run", path: "/d/run.zip", state: .running, received: 1, total: 10)
        let done = (1...20).map { "d\($0)" }
        for id in done { list.update(id: id, path: "/d/\(id).txt", state: .done, received: 5, total: 5) }
        // The panel keeps 20 rows, so the oldest finished one made room and the running one stayed.
        #expect(list.rows.map(\.id) == done.reversed().dropLast() + ["run"])

        list.update(id: "run", path: "/d/run.zip", state: .running, received: 5, total: 10)
        #expect(list.rows.count == 20)
        list.remove("d5")
        #expect(list.rows.count == 19)
        #expect(!list.rows.contains { $0.id == "d5" })

        // The engine can report a download again after it finishes, so a row the user removed or the cap dropped stays gone.
        for id in ["d1", "d5"] { list.update(id: id, path: "/d/\(id).txt", state: .done, received: 5, total: 5) }
        #expect(list.rows.count == 19)
        #expect(!list.rows.contains { $0.id == "d1" || $0.id == "d5" })
    }

    @Test func theRingIsTheRunningDownloadsShareOfTheirKnownSizes() {
        var list = DownloadList()
        #expect(list.ring == nil)
        list.update(id: "done", path: "/d/done.zip", state: .done, received: 50, total: 50)
        list.update(id: "failed", path: "/d/failed.zip", state: .failed, received: 5, total: 50)
        #expect(list.ring == nil)

        list.update(id: "a", path: "/d/a.zip", state: .running, received: 2, total: 10)
        #expect(list.ring == 0.2)
        list.update(id: "b", path: "/d/b.zip", state: .running, received: 18, total: 30)
        #expect(list.ring == 0.5)

        // A download with no size has nothing to add, so the sized ones alone set the ring.
        list.update(id: "c", path: "/d/c.zip", state: .running, received: 900, total: 0)
        #expect(list.ring == 0.5)
        list.update(id: "a", path: "/d/a.zip", state: .done, received: 10, total: 10)
        list.update(id: "b", path: "/d/b.zip", state: .cancelled, received: 18, total: 30)
        #expect(list.ring == 0.25)

        list.update(id: "c", path: "/d/c.zip", state: .done, received: 900, total: 0)
        #expect(list.ring == nil)
    }

    @Test func theRingStopsAtFullWhenADownloadPassesItsReportedSize() {
        var list = DownloadList()
        list.update(id: "a", path: "/d/a.zip", state: .running, received: 12, total: 10)
        #expect(list.ring == 1)
    }

    @Test func updateSaysWhenTheStateChangesAndNotOnProgress() {
        var list = DownloadList()
        let changes = [(DownloadList.State.running, 0), (.running, 4), (.done, 10), (.done, 10)].map { state, received in
            list.update(id: "a", path: "/d/a.zip", state: state, received: Int64(received), total: 10)
        }
        #expect(changes == [true, false, true, false])
    }

    @Test func detailShowsPercentSizeOrOutcome() {
        var list = DownloadList()
        list.update(id: "known", path: "/d/known.zip", state: .running, received: 420_000, total: 1_000_000)
        list.update(id: "unknown", path: "/d/unknown.zip", state: .running, received: 1_200_000, total: 0)
        list.update(id: "done", path: "/d/report.pdf", state: .done, received: 5_000_000, total: 5_000_000)
        list.update(id: "failed", path: "/d/f.zip", state: .failed, received: 3, total: 10)
        list.update(id: "cancelled", path: "/d/c.zip", state: .cancelled, received: 3, total: 10)
        let rows = Dictionary(uniqueKeysWithValues: list.rows.map { ($0.id, $0) })
        #expect(rows["known"]?.detail == "42%")
        #expect(rows["known"]?.tip == "420 KB of 1 MB")
        #expect(rows["unknown"]?.detail == "1.2 MB")
        #expect(rows["done"]?.detail == "5 MB")
        #expect(rows["done"]?.name == "report.pdf")
        #expect(rows["failed"]?.detail == "Failed")
        #expect(rows["cancelled"]?.detail == "Cancelled")

        var started = DownloadList()
        started.update(id: "started", path: "/d/started.zip", state: .running, received: 0, total: 0)
        #expect(started.rows.first?.detail == "0 bytes")
    }
}
