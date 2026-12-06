import Foundation
import Testing
import HushCore

@Suite struct FailedLoadsTests {
    private func load(_ id: UInt64, _ url: String = "http://a.test/api/due", kind: String = "fetch", main: Bool = true, method: String = "GET") -> FailedLoads.Load {
        FailedLoads.Load(id: id, method: method, url: url, kind: kind, main: main)
    }

    private func error(_ code: Int, domain: String = NSURLErrorDomain, text: String = "Could not connect to the server.") -> FailedLoads.Failure {
        FailedLoads.Failure(domain: domain, code: code, text: text)
    }

    private func rows(_ record: FailedLoads, now: TimeInterval = 100) -> [JSON] {
        record.report(now: now).array ?? []
    }

    @Test func aFetchOrAnXHRThatAnswers400OrMoreCounts() {
        var record = FailedLoads()
        record.answered(load(1), status: 399, at: 1)
        #expect(record.entries.isEmpty)
        record.answered(load(2, "http://a.test/a"), status: 400, at: 1)
        record.answered(load(3, "http://a.test/b", kind: "xhr", main: false), status: 503, at: 2)
        #expect(record.entries.map(\.url) == ["http://a.test/a", "http://a.test/b"])
        #expect(record.entries.map(\.outcome) == [.status(400), .status(503)])
    }

    @Test func onlyTheMainFramesDocumentCountsAmongDocuments() {
        var record = FailedLoads()
        record.answered(load(1, "http://a.test/", kind: "document", main: true), status: 500, at: 1)
        record.answered(load(2, "http://b.test/frame", kind: "document", main: false), status: 404, at: 1)
        #expect(record.entries.map(\.url) == ["http://a.test/"])
        #expect(record.entries.map(\.kind) == ["document"])
    }

    @Test func anImageFontScriptOrStylesheetNeverCounts() {
        var record = FailedLoads()
        for (id, kind) in ["image", "font", "script", "stylesheet", "media", "ping", "other"].enumerated() {
            record.answered(load(UInt64(id), "http://a.test/\(kind)", kind: kind), status: 404, at: 1)
            record.ended(load(UInt64(id), "http://a.test/\(kind)", kind: kind), error: error(NSURLErrorCannotConnectToHost), at: 1)
        }
        #expect(record.entries.isEmpty)
        #expect(record.entries.isEmpty && !record.awaitsEnd)
    }

    @Test func aLoadThatEndsInAnErrorCountsWithItsText() {
        var record = FailedLoads()
        record.ended(load(1, "http://b.test/x"), error: error(NSURLErrorCannotConnectToHost), at: 1)
        record.ended(load(2, "http://a.test/ok"), error: nil, at: 1)
        #expect(record.entries.map(\.outcome) == [.error("Could not connect to the server.")])
    }

    @Test func aCancelledLoadADownloadAndAContentBlockersBlockNeverCount() {
        var record = FailedLoads()
        record.ended(load(1), error: error(NSURLErrorCancelled, text: "cancelled"), at: 1)
        record.ended(load(2, kind: "document"), error: error(102, domain: "WebKitErrorDomain", text: "Frame load interrupted"), at: 1)
        record.ended(load(3), error: error(104, domain: "WebKitErrorDomain", text: "The URL was blocked by a content blocker"), at: 1)
        #expect(record.entries.isEmpty)
    }

    @Test func aStatusThatCountedAndThenAnErrorCountsOnce() {
        var record = FailedLoads()
        record.answered(load(1), status: 503, at: 1)
        #expect(record.awaitsEnd)
        record.ended(load(1), error: error(NSURLErrorNetworkConnectionLost, text: "The network connection was lost."), at: 2)
        #expect(record.entries.map(\.outcome) == [.status(503)])
        #expect(!record.awaitsEnd)
    }

    @Test func aMainFrameDocumentRequestStartsANewRecord() {
        var record = FailedLoads()
        record.answered(load(1), status: 503, at: 1)
        record.started(kind: "document", main: false)
        record.started(kind: "fetch", main: true)
        #expect(record.entries.count == 1)
        record.started(kind: "document", main: true)
        #expect(record.entries.isEmpty)
        #expect(record.entries.isEmpty && !record.awaitsEnd)
        record.ended(load(1), error: error(NSURLErrorNetworkConnectionLost), at: 2)
        #expect(record.entries.count == 1)
    }

    @Test func aCommitKeepsTheRecordItsOwnDocumentRequestStarted() {
        var record = FailedLoads()
        record.answered(load(1, "http://a.test/old"), status: 503, at: 1)
        record.started(kind: "document", main: true)
        record.answered(load(2, "http://a.test/", kind: "document"), status: 500, at: 2)
        record.committed()
        #expect(record.entries.map(\.url) == ["http://a.test/"])
    }

    @Test func aCommitWithNoDocumentRequestSinceTheLastStartsANewRecord() {
        var record = FailedLoads()
        record.started(kind: "document", main: true)
        record.committed()
        record.answered(load(1), status: 503, at: 1)
        record.committed()
        #expect(record.entries.isEmpty && !record.awaitsEnd)
    }

    @Test func anUnwatchedCommitStartsANewRecordAndAnEndAfterTheWatchIsForgotten() {
        var record = FailedLoads()
        record.answered(load(1), status: 503, at: 1)
        record.unwatched()
        #expect(!record.awaitsEnd)
        #expect(record.entries.count == 1)
        record.committed()
        #expect(record.entries.isEmpty && !record.awaitsEnd)
    }

    @Test func aRepeatFoldsIntoOneEntryWithItsCountAndNewestTime() {
        var record = FailedLoads()
        record.answered(load(1, "http://a.test/p4"), status: 500, at: 1)
        record.answered(load(2, "http://a.test/due"), status: 503, at: 2)
        record.answered(load(3, "http://a.test/p4"), status: 500, at: 3)
        record.answered(load(4, "http://a.test/p4"), status: 500, at: 4)
        record.answered(load(5, "http://a.test/p4"), status: 502, at: 5)
        record.answered(load(6, "http://a.test/p4", method: "POST"), status: 500, at: 6)
        #expect(record.entries.map(\.url) == ["http://a.test/due", "http://a.test/p4", "http://a.test/p4", "http://a.test/p4"])
        #expect(record.entries.map(\.count) == [1, 3, 1, 1])
        #expect(record.entries[1].at == 4)
    }

    @Test func theRecordKeepsTheNewest20() {
        var record = FailedLoads()
        for n in 1...25 { record.answered(load(UInt64(n), "http://a.test/\(n)"), status: 500, at: Double(n)) }
        #expect(record.entries.count == 20)
        #expect(record.entries.first?.url == "http://a.test/6")
        #expect(record.entries.last?.url == "http://a.test/25")
    }

    @Test func theReportListsNewestFirstWithSecondsSinceAtReplyTime() {
        var record = FailedLoads()
        record.answered(load(1, "http://a.test/due"), status: 503, at: 90)
        record.ended(load(2, "http://b.test/x", kind: "xhr"), error: error(NSURLErrorCannotConnectToHost), at: 95.6)
        record.answered(load(3, "http://a.test/due"), status: 503, at: 96)
        #expect(rows(record, now: 100) == [
            ["method": "GET", "url": "http://a.test/due", "status": 503, "kind": "fetch", "count": 2, "ago": 4],
            ["method": "GET", "url": "http://b.test/x", "error": "Could not connect to the server.", "kind": "xhr", "count": 1, "ago": 4],
        ])
        #expect(rows(FailedLoads()) == [])
    }

    @Test func aLongAddressOrErrorIsCutSoTheReplyStaysSmall() {
        var record = FailedLoads()
        let long = "http://a.test/" + String(repeating: "x", count: 5000)
        record.ended(load(1, long), error: error(NSURLErrorCannotConnectToHost, text: String(repeating: "e", count: 1000)), at: 1)
        #expect(record.entries[0].url.count == FailedLoads.longest)
        if case .error(let text) = record.entries[0].outcome { #expect(text.count == 300) } else { Issue.record("no error") }
    }
}
