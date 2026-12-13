import Foundation
import Testing
@testable import HushCore

@Suite struct StoreUpdatesTests {
    private let a = String(repeating: "a", count: 32)
    private let b = String(repeating: "b", count: 32)
    private let c = String(repeating: "c", count: 32)
    private let store = "https://clients2.google.com/service/update2/crx"

    @Test func aVersionIsOneToFourDottedNumbers() {
        for good in ["1", "1.2", "1.2.3", "1.2.3.4", "0", "2026.1116.1650", "0.0.0.1", "01.2", "999999999"] {
            #expect(ChromeVersion(good) != nil, "\(good)")
        }
        for bad in ["", ".", "1.", ".1", "1..2", "1.2.3.4.5", "1.a", "v1", "1.2-beta", "-1", " 1", "1 ", "1,2", "1234567890", "١.٢"] {
            #expect(ChromeVersion(bad) == nil, "\(bad)")
        }
    }

    @Test func versionsCompareNumberByNumber() {
        #expect(ChromeVersion.newer("1.10", than: "1.9"))
        #expect(ChromeVersion.newer("2", than: "1.9.9.9"))
        #expect(ChromeVersion.newer("1.0.0.1", than: "1"))
        #expect(ChromeVersion.newer("2026.1116.1650", than: "2026.1116.165"))
        #expect(ChromeVersion.newer("3.1", than: "3.0"))
        #expect(!ChromeVersion.newer("1.9", than: "1.10"))
        #expect(!ChromeVersion.newer("3.0", than: "3.0"))
        #expect(!ChromeVersion.newer("3", than: "3.0.0.0"))
        #expect(!ChromeVersion.newer("03.1", than: "3.1"))
        #expect(ChromeVersion("1.0") == ChromeVersion("1"))
        #expect(ChromeVersion("1.2")! < ChromeVersion("1.2.0.1")!)
    }

    @Test func aVersionThatIsntOneIsNeverNewer() {
        #expect(!ChromeVersion.newer("banana", than: "1"))
        #expect(!ChromeVersion.newer("2", than: "banana"))
        #expect(!ChromeVersion.newer("", than: ""))
    }

    @Test func onlyACopyFromTheStoreIsChecked() {
        #expect(StoreCopy(id: a, version: "1", marked: true, updateURL: nil).fromStore)
        #expect(StoreCopy(id: a, version: "1", marked: false, updateURL: store).fromStore)
        #expect(StoreCopy(id: a, version: "1", marked: false, updateURL: "HTTPS://Clients2.Google.com/service/update2/crx").fromStore)
        for other in [nil, "", "https://example.com/updates.xml", "http://clients2.google.com/service/update2/crx",
                      "https://clients2.google.com.example.com/service/update2/crx", "https://clients2.google.com/other", "not a link"] {
            #expect(!StoreCopy(id: a, version: "1", marked: false, updateURL: other).fromStore, "\(other ?? "nil")")
        }
    }

    @Test func aCheckAsksOncePerExtensionWithItsOldestVersion() {
        let copies = [
            StoreCopy(id: b, version: "2.1", marked: true, updateURL: nil),
            StoreCopy(id: a, version: "1.10", marked: false, updateURL: store),
            StoreCopy(id: a, version: "1.9", marked: true, updateURL: nil),
            StoreCopy(id: c, version: "5", marked: false, updateURL: nil),
            StoreCopy(id: "not an id", version: "5", marked: true, updateURL: nil),
            StoreCopy(id: String(repeating: "d", count: 32), version: "five", marked: true, updateURL: nil),
        ]
        #expect(UpdatePlan.asks(copies) == [UpdateAsk(id: a, version: "1.9"), UpdateAsk(id: b, version: "2.1")])
        #expect(UpdatePlan.asks([]) == [])
    }

    @Test func theCheckAddressNamesEachExtensionAndItsVersion() {
        let asks = [UpdateAsk(id: a, version: "1.9"), UpdateAsk(id: b, version: "2.1")]
        #expect(StoreEndpoint().updateCheck(asks).absoluteString ==
            "https://clients2.google.com/service/update2/crx?response=updatecheck&prodversion=\(StoreEndpoint.prodversion)&acceptformat=crx3"
            + "&x=id%3D\(a)%26v%3D1.9%26uc&x=id%3D\(b)%26v%3D2.1%26uc")
        let test = StoreEndpoint(base: URL(string: "http://127.0.0.1:4010/store/")!).updateCheck([asks[0]])
        #expect(test.absoluteString == "http://127.0.0.1:4010/store/crx?response=updatecheck&prodversion=\(StoreEndpoint.prodversion)&acceptformat=crx3&x=id%3D\(a)%26v%3D1.9%26uc")
    }

    @Test func theStoresAnswerSaysWhichExtensionsHaveANewerVersion() throws {
        // The shape Google's update address answered with on Nov 21 2026.
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?><gupdate xmlns="http://www.google.com/update2/response" protocol="2.0" server="prod">\
        <daystart elapsed_days="7264" elapsed_seconds="13118"/>\
        <app appid="\(c)" status="error-unknownApplication"/>\
        <app appid="\(a)" cohort="1::" cohortname="" status="ok"><updatecheck _esbAllowlist="true" codebase="https://clients2.googleusercontent.com/crx/blobs/x/A.crx" \
        fp="1.09" hash_sha256="09" protected="0" size="9097388" status="ok" version="2026.1116.1650"/></app>\
        <app appid="\(b)" cohort="1::" cohortname="" status="ok"><updatecheck _esbAllowlist="true" status="noupdate"/></app></gupdate>
        """
        let answers = try #require(UpdateAnswers.parse(Data(xml.utf8)))
        #expect(answers == [a: .newer("2026.1116.1650"), b: .current, c: .unknown("error-unknownApplication")])
    }

    @Test func anAnswerThatIsntTheStoresIsRefused() {
        for bad in ["", "<html><body>Sign in to the hotel's network</body></html>", "<gupdate><app appid=", "{\"gupdate\": 1}"] {
            #expect(UpdateAnswers.parse(Data(bad.utf8)) == nil, "\(bad)")
        }
        #expect(UpdateAnswers.parse(Data(repeating: 0x20, count: UpdateAnswers.cap + 1)) == nil)
    }

    @Test func anAnswersOddPartsNeverReachTheLogAsTheyCame() throws {
        let xml = """
        <gupdate><app appid="\(a)" status="ok"><updatecheck status="ok" version="one"/></app>\
        <app appid="\(b)" status="a host.example/path?x=1 and a very long story that goes on and on"/>\
        <app appid="someone else" status="ok"><updatecheck status="noupdate"/></app>\
        <app appid="\(c)" status="ok"/></gupdate>
        """
        let answers = try #require(UpdateAnswers.parse(Data(xml.utf8)))
        #expect(answers == [a: .unknown("badVersion"), b: .unknown("ahostexamplepathx1andaverylongstorythatg"), c: .unknown("noAnswer")])
    }

    @Test func aCheckIsDueADayAfterTheLastOne() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(UpdatePlan.nextCheck(UpdateState(), now: now) == now)
        #expect(UpdatePlan.nextCheck(UpdateState(checked: now - 3600), now: now) == now + 86400 - 3600)
        #expect(UpdatePlan.nextCheck(UpdateState(checked: now - 86400), now: now) == now)
        #expect(UpdatePlan.nextCheck(UpdateState(checked: now - 3 * 86400), now: now) < now)
        // A clock set back leaves the last check in the future, so that check counts as old.
        #expect(UpdatePlan.nextCheck(UpdateState(checked: now + 2 * 86400), now: now) == now)
    }

    @Test func aFailedCheckWaitsLongerEachTimeUpToADay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let waits = (1...7).map { UpdatePlan.nextCheck(UpdateState(checked: now, failures: $0), now: now).timeIntervalSince(now) }
        #expect(waits == [3600, 7200, 14400, 28800, 57600, 86400, 86400])
        #expect(UpdatePlan.nextCheck(UpdateState(checked: now - 3599, failures: 1), now: now) > now)
        #expect(UpdatePlan.nextCheck(UpdateState(checked: now - 3600, failures: 1), now: now) == now)
        #expect(UpdatePlan.nextCheck(UpdateState(checked: now, failures: 400), now: now) == now + 86400)
    }

    @Test func anUpdateInstallsByItselfOnlyWithNoNewPermission() {
        #expect(UpdatePlan.step(installed: "3.0", found: "3.1", more: []) == .apply)
        #expect(UpdatePlan.step(installed: "3.0", found: "3.1", more: ["Read your browsing history"]) == .ask)
        #expect(UpdatePlan.step(installed: "3.1", found: "3.1", more: ["Read your browsing history"]) == .current)
        #expect(UpdatePlan.step(installed: "3.1", found: "3.0", more: []) == .current)
        #expect(UpdatePlan.step(installed: "3.1", found: "soon", more: []) == .current)
    }

    @Test func theUsersYesCoversThatVersionAndNoLaterOne() {
        let more = ["Read your browsing history"]
        #expect(UpdatePlan.step(installed: "3.0", found: "3.1", more: more, approved: "3.1") == .apply)
        #expect(UpdatePlan.step(installed: "3.0", found: "3.1", more: more, approved: "3.1.0") == .apply)
        #expect(UpdatePlan.step(installed: "3.0", found: "3.2", more: more, approved: "3.1") == .ask)
        #expect(UpdatePlan.step(installed: "3.0", found: "3.1", more: more, approved: "later") == .ask)
        #expect(UpdatePlan.step(installed: "3.1", found: "3.1", more: more, approved: "3.1") == .current)
    }

    @Test func aDeclinedVersionStaysCurrentUntilANewerOneArrives() {
        let more = ["Read your browsing history"]
        #expect(UpdatePlan.step(installed: "3.0", found: "3.1", more: more, declined: "3.1") == .current)
        #expect(UpdatePlan.step(installed: "3.0", found: "3.1", more: [], declined: "3.1.0") == .current)
        #expect(UpdatePlan.step(installed: "3.0", found: "3.2", more: more, declined: "3.1") == .ask)
        #expect(UpdatePlan.step(installed: "3.0", found: "3.2", more: [], declined: "3.1") == .apply)
        #expect(UpdatePlan.step(installed: "3.0", found: "3.1", more: more, declined: "soon") == .ask)
        #expect(UpdatePlan.step(installed: "3.0", found: "3.1", more: more, approved: "3.1", declined: "3.1") == .apply)
    }

    @Test func theLineUnderTheTitleFollowsWhatWaitsThenWhatFailed() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(UpdateLine(UpdateState()) == .never)
        #expect(UpdateLine(UpdateState(checked: now)) == .current(now))
        #expect(UpdateLine(UpdateState(checked: now, failures: 2)) == .failed)
        #expect(UpdateLine(UpdateState(failures: 1)) == .failed)
        #expect(UpdateLine(UpdateState(checked: now, failures: 2, waiting: [a: "3.1", b: "2"])) == .waiting(2))
        #expect(UpdateLine(UpdateState(waiting: [a: "3.1"])) == .waiting(1))
    }

    @Test func theStateFileKeepsItsTimesAndReadsAnOlderShape() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let state = UpdateState(checked: now, failures: 2, waiting: [a: "3.1"], kept: [b: "2.0"], approved: [a: "3.0"], declined: [c: "4.0"], added: [a: ["Read your browsing history"]])
        #expect(try UpdateState.read(state.written()) == state)
        #expect(try UpdateState.read(Data("{}".utf8)) == UpdateState())
        #expect(try UpdateState.read(Data("{\"checked\": 1800000000}".utf8)) == UpdateState(checked: now))
        #expect(throws: (any Error).self) { try UpdateState.read(Data("[]".utf8)) }
    }

    @Test func aCheckForgetsTheExtensionsThatLeft() {
        let state = UpdateState(waiting: [a: "3.1", b: "2"], kept: [b: "2.0", c: "1"], approved: [a: "3.0", c: "9"], declined: [a: "3.1", c: "5"],
                                added: [a: ["x"], c: ["y"]])
        #expect(state.only([a, b]) == UpdateState(waiting: [a: "3.1", b: "2"], kept: [b: "2.0"], approved: [a: "3.0"], declined: [a: "3.1"], added: [a: ["x"]]))
        #expect(state.only([]) == UpdateState())
    }

    @Test func aCheckSaysWhatItDid() {
        #expect(UpdateReport().said == "Every extension is up to date")
        #expect(UpdateReport(updated: [.init(name: "Hush Stored", version: "3.1")]).said == "Updated Hush Stored to 3.1")
        #expect(UpdateReport(updated: [.init(name: "One", version: "2"), .init(name: "Two", version: "3")]).said == "Updated 2 extensions")
        #expect(UpdateReport(waiting: 1).said == "1 extension has an update that needs your OK")
        #expect(UpdateReport(waiting: 3).said == "3 extensions have an update that needs your OK")
        #expect(UpdateReport(updated: [.init(name: "One", version: "2")], waiting: 1).said == "Updated One to 2, and 1 more needs your OK")
        #expect(UpdateReport(updated: [.init(name: "One", version: "2"), .init(name: "Two", version: "3")], waiting: 2).said == "Updated 2 extensions, and 2 more need your OK")
        #expect(UpdateReport().kind == .note)
        #expect(UpdateReport(waiting: 1).kind == .note)
        #expect(UpdateReport(updated: [.init(name: "One", version: "2")]).kind == .done)
    }
}
