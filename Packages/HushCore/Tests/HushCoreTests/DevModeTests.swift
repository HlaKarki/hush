import Foundation
import Testing
import HushCore

@Suite struct DevModeTests {
    @Test func devServersCountAsLocal() {
        for host in ["localhost", "LOCALHOST", "localhost.", "app.localhost", "127.0.0.1", "127.1.2.3", "::1", "[::1]", "0.0.0.0",
                     "shop.test", "sam-mac.local"] {
            #expect(DevModeFile.isLocal(host), "\(host)")
        }
    }

    @Test func publicAndLookalikeHostsAreNotLocal() {
        for host in ["example.com", "localhost.com", "mylocalhost", "127.example.com", "128.0.0.1", "10.0.0.5", "test.com", "local", ""] {
            #expect(!DevModeFile.isLocal(host), "\(host)")
        }
    }

    @Test func aLocalHostIsItsOwnKeyAndOtherHostsShareTheirSite() {
        #expect(DevModeFile.key("App.Localhost") == "app.localhost")
        #expect(DevModeFile.key("[::1]") == "::1")
        #expect(DevModeFile.key("www.example.com") == "example.com")
        #expect(DevModeFile.key("app.example.com") == "example.com")
        #expect(DevModeFile.key(" ") == nil)
    }

    @Test func localHostsShowUntilTurnedOffAndOthersOnlyWhenTurnedOn() {
        let file = DevModeFile(on: ["example.com"], off: ["localhost"])
        #expect(!file.shows("localhost"))
        #expect(file.shows("app.localhost"))
        #expect(file.shows("127.0.0.1"))
        #expect(file.shows("docs.example.com"))
        #expect(!file.shows("example.org"))
        #expect(!file.shows(""))
    }

    @Test func aToggleFlipsTheSiteAndASecondToggleUndoesIt() {
        let empty = DevModeFile()
        let localOff = empty.toggled("127.0.0.1")
        #expect(localOff == DevModeFile(on: [], off: ["127.0.0.1"]))
        #expect(localOff.toggled("127.0.0.1") == empty)
        let siteOn = empty.toggled("www.example.com")
        #expect(siteOn == DevModeFile(on: ["example.com"], off: []))
        #expect(siteOn.toggled("app.example.com") == empty)
        #expect(empty.toggled(" ") == empty)
    }

    @Test func theFileRoundTripsThroughJSON() throws {
        let file = DevModeFile(on: ["example.com"], off: ["localhost"])
        let data = try JSONEncoder().encode(file)
        #expect(try JSONDecoder().decode(DevModeFile.self, from: data) == file)
    }
}
