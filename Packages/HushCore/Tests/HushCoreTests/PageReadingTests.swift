import Foundation
import HushCore
import Testing

@Suite struct PageReadingTests {
    private let full: [String: Any] = [
        "now": 1110.0, "requestStart": 96.0, "responseStart": 167.0, "dom": 640.0, "loaded": 990.0, "type": "navigate", "paint": 388.0,
    ]

    @Test func aFreshAnswerGivesEachStepAndThePaint() {
        let reading = PageReading(full, age: 1112, waited: 8)
        #expect(reading.timing == TraceEntry.PageTiming(before: 96, server: 71, dom: 640, loaded: 990, kind: "navigate"))
        #expect(reading.paint == 388)
    }

    @Test func numbersAsWebKitHandsThemOverReadTheSame() {
        let bridged: NSDictionary = ["now": NSNumber(value: 320), "requestStart": NSNumber(value: 1), "responseStart": NSNumber(value: 303),
                                     "dom": NSNumber(value: 307), "loaded": NSNumber(value: 307.5), "type": "reload" as NSString, "paint": NSNumber(value: 308)]
        let reading = PageReading(bridged, age: 315, waited: 3)
        #expect(reading.timing == TraceEntry.PageTiming(before: 1, server: 302, dom: 307, loaded: 307.5, kind: "reload"))
        #expect(reading.paint == 308)
    }

    @Test func aPaintThePageDatesBeforeTheCommitSitsAtTheCommit() {
        #expect(PageReading(full, age: 1112, waited: 8, committed: 388.4).paint == 388.4)
        #expect(PageReading(full, age: 1112, waited: 8, committed: 200).paint == 388)
        #expect(PageReading(full, age: 1112, waited: 8, committed: nil).paint == 388)
    }

    @Test func anEventThatHasNotEndedYetReadsAsNoValue() {
        var answer = full
        answer["loaded"] = 0.0
        answer["dom"] = 0.0
        answer["paint"] = 0.0
        let reading = PageReading(answer, age: 1112, waited: 8)
        #expect(reading.timing == TraceEntry.PageTiming(before: 96, server: 71, kind: "navigate"))
        #expect(reading.paint == nil)
    }

    @Test func aPageWithNoNavigationEntryKeepsItsPaintAndGivesNoTiming() {
        let reading = PageReading(["now": 50.0, "paint": 20.0, "requestStart": NSNull()], age: 52, waited: 2)
        #expect(reading.timing == nil)
        #expect(reading.paint == 20)
    }

    @Test func aResponseNotYetStartedGivesNoServerTime() {
        var answer = full
        answer["responseStart"] = 0.0
        #expect(PageReading(answer, age: 1112, waited: 8).timing?.server == nil)
        answer.removeValue(forKey: "responseStart")
        #expect(PageReading(answer, age: 1112, waited: 8).timing?.server == nil)
    }

    @Test func aReadThatWaitedOverASecondGivesNothing() {
        #expect(PageReading(full, age: 1112, waited: 1000).timing != nil)
        let late = PageReading(full, age: 2200, waited: 1000.5)
        #expect(late.timing == nil)
        #expect(late.paint == nil)
    }

    // WebKit's back and forward cache brings a document back with the entries of its first load, so those say nothing about this one.
    @Test func entriesOfAnOlderDocumentGiveNothing() {
        var answer = full
        answer["now"] = 64_000.0
        let reading = PageReading(answer, age: 40, waited: 2)
        #expect(reading.timing == nil)
        #expect(reading.paint == nil)
        answer["now"] = 1040.0
        #expect(PageReading(answer, age: 40, waited: 2).timing != nil)
    }

    @Test func anAnswerThatIsNoObjectGivesNothing() {
        for answer: Any? in [nil, NSNull(), "navigate", 12.0] {
            let reading = PageReading(answer, age: 100, waited: 2)
            #expect(reading.timing == nil)
            #expect(reading.paint == nil)
        }
        #expect(PageReading(["requestStart": 5.0], age: 100, waited: 2).timing == nil)
    }
}
