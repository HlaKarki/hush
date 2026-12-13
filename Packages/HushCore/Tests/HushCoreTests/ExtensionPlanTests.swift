import Foundation
import Testing
import HushCore

@Suite struct ExtensionPlanTests {
    private let spaces = ["general", "campus", "work"]

    private func steps(_ shares: ExtensionShares, _ space: String, _ installed: Set<String> = []) -> [ExtensionStep] {
        ExtensionPlan.steps(shares, spaces: [space], installed: installed).steps
    }

    // Spaces on one profile hold one copy of each extension, so they gain and lose it together.
    @Test func spacesOnOneProfileGainAndLoseItTogether() {
        let all = ["general", "sam", "campus"]
        var shares = ExtensionShares()
        shares.share("adguard", name: "AdGuard", path: nil)
        shares.removed("adguard", from: ["general", "sam"], everywhere: false, spaces: all)
        #expect(ExtensionPlan.steps(shares, spaces: ["general", "sam"], installed: []).steps == [])
        #expect(steps(shares, "campus") == [.install(id: "adguard", path: nil)])
        shares.added("adguard", in: ["general", "sam"])
        #expect(shares.shared == [.init(id: "adguard", name: "AdGuard", path: nil, except: [])])
        // A profile keeps it while one of its Spaces still wants it.
        shares.removed("adguard", from: ["sam"], everywhere: false, spaces: all)
        #expect(ExtensionPlan.steps(shares, spaces: ["general", "sam"], installed: []).steps == [.install(id: "adguard", path: nil)])
        shares.removed("adguard", from: ["campus"], everywhere: true, spaces: all)
        #expect(shares.removals == ["adguard": ["general"]])
        let general = ExtensionPlan.steps(shares, spaces: ["general", "sam"], installed: ["adguard"])
        #expect(general.steps == [.uninstall(id: "adguard")])
        #expect(general.shares.removals == [:])
    }

    @Test func aSpaceMadeOnAnotherSpacesProfileGoesWithoutWhatThatSpaceWentWithout() {
        let all = ["general", "campus"]
        var shares = ExtensionShares()
        shares.share("adguard", name: "AdGuard", path: nil)
        shares.share("verify", name: "Hush Verify", path: "/tmp/verify")
        shares.removed("adguard", from: ["general"], everywhere: false, spaces: all)
        shares.removed("verify", from: ["campus"], everywhere: true, spaces: all)
        shares.joined("store", like: "general")
        #expect(ExtensionPlan.steps(shares, spaces: ["general", "store"], installed: ["verify"]).steps == [.uninstall(id: "verify")])
        #expect(shares.shared == [.init(id: "adguard", name: "AdGuard", path: nil, except: ["general", "store"])])
        #expect(shares.removals == ["verify": ["general", "store"]])
    }

    @Test func aSharedExtensionInstallsWhereItIsMissing() {
        var shares = ExtensionShares()
        shares.share("adguard", name: "AdGuard", path: nil)
        shares.share("verify", name: "Hush Verify", path: "/tmp/verify")
        #expect(steps(shares, "campus") == [.install(id: "adguard", path: nil), .install(id: "verify", path: "/tmp/verify")])
        #expect(steps(shares, "campus", ["adguard"]) == [.install(id: "verify", path: "/tmp/verify")])
        #expect(steps(shares, "campus", ["adguard", "verify", "other"]) == [])
        #expect(ExtensionPlan.steps(shares, spaces: ["campus"], installed: []).shares == shares)
    }

    @Test func aSpaceTheUserRemovedItFromStaysWithoutIt() {
        var shares = ExtensionShares()
        shares.share("adguard", name: "AdGuard", path: nil)
        shares.removed("adguard", from: ["campus"], everywhere: false, spaces: spaces)
        #expect(shares.isShared("adguard"))
        #expect(steps(shares, "campus") == [])
        #expect(steps(shares, "work") == [.install(id: "adguard", path: nil)])
        // A removal recorded twice still excepts the Space once.
        shares.removed("adguard", from: ["campus"], everywhere: false, spaces: spaces)
        #expect(shares.shared == [.init(id: "adguard", name: "AdGuard", path: nil, except: ["campus"])])
    }

    @Test func removingEverywhereTakesItFromEachOtherSpaceOnce() {
        var shares = ExtensionShares()
        shares.share("adguard", name: "AdGuard", path: nil)
        shares.removed("adguard", from: ["general"], everywhere: true, spaces: spaces)
        #expect(!shares.isShared("adguard"))
        #expect(shares.removals == ["adguard": ["campus", "work"]])
        let campus = ExtensionPlan.steps(shares, spaces: ["campus"], installed: ["adguard"])
        #expect(campus.steps == [.uninstall(id: "adguard")])
        #expect(campus.shares.removals == ["adguard": ["work"]])
        // A Space that never got it only leaves the list.
        let work = ExtensionPlan.steps(campus.shares, spaces: ["work"], installed: [])
        #expect(work.steps == [])
        #expect(work.shares.removals == [:])
        #expect(steps(work.shares, "campus", ["adguard"]) == [])
    }

    @Test func removeFromOtherSpacesKeepsThisOneAndSkipsExceptedSpaces() {
        var shares = ExtensionShares()
        shares.share("adguard", name: "AdGuard", path: nil)
        shares.removed("adguard", from: ["work"], everywhere: false, spaces: spaces)
        shares.unshare("adguard", keep: ["general"], spaces: spaces)
        #expect(shares.shared == [])
        #expect(shares.removals == ["adguard": ["campus"]])
        #expect(steps(shares, "general", ["adguard"]) == [])
    }

    @Test func sharingAgainClearsWhatWasPending() {
        var shares = ExtensionShares()
        shares.share("adguard", name: "AdGuard", path: nil)
        shares.removed("adguard", from: ["campus"], everywhere: false, spaces: spaces)
        shares.share("adguard", name: "AdGuard Blocker", path: nil)
        #expect(shares.shared == [.init(id: "adguard", name: "AdGuard Blocker", path: nil, except: [])])
        shares.unshare("adguard", keep: ["general"], spaces: spaces)
        shares.share("adguard", name: "AdGuard", path: nil)
        #expect(shares.removals == [:])
        #expect(steps(shares, "campus", ["adguard"]) == [])
    }

    @Test func addingItBackInASpaceEndsItsException() {
        var shares = ExtensionShares()
        shares.share("adguard", name: "AdGuard", path: nil)
        shares.removed("adguard", from: ["campus"], everywhere: false, spaces: spaces)
        shares.added("adguard", in: ["campus"])
        #expect(shares.shared == [.init(id: "adguard", name: "AdGuard", path: nil, except: [])])
        // An extension added by hand while it was due to go stays.
        shares.unshare("adguard", keep: ["general"], spaces: spaces)
        shares.added("adguard", in: ["work"])
        #expect(shares.removals == ["adguard": ["campus"]])
        shares.added("other", in: ["work"])
        #expect(shares.shared == [])
    }

    @Test func aDeletedSpaceLeavesEveryRecord() {
        var shares = ExtensionShares()
        shares.share("adguard", name: "AdGuard", path: nil)
        shares.share("verify", name: "Hush Verify", path: "/tmp/verify")
        shares.removed("adguard", from: ["campus"], everywhere: false, spaces: spaces)
        shares.unshare("verify", keep: ["general"], spaces: spaces)
        shares.dropSpace("campus")
        #expect(shares.shared == [.init(id: "adguard", name: "AdGuard", path: nil, except: [])])
        #expect(shares.removals == ["verify": ["work"]])
        shares.dropSpace("work")
        #expect(shares.removals == [:])
    }

    @Test func removingAnExtensionThatIsNotSharedChangesNothing() {
        var shares = ExtensionShares()
        shares.removed("adguard", from: ["campus"], everywhere: true, spaces: spaces)
        shares.unshare("adguard", keep: ["campus"], spaces: spaces)
        #expect(shares == ExtensionShares())
    }

    @Test func theFileKeepsEveryField() throws {
        var shares = ExtensionShares()
        shares.share("verify", name: "Hush Verify", path: "/tmp/verify")
        shares.share("adguard", name: "AdGuard", path: nil)
        shares.removed("adguard", from: ["campus"], everywhere: false, spaces: spaces)
        shares.unshare("verify", keep: ["general"], spaces: spaces)
        let back = try JSONDecoder().decode(ExtensionShares.self, from: JSONEncoder().encode(shares))
        #expect(back == shares)
        let old = try JSONDecoder().decode(ExtensionShares.self, from: Data(#"{"shared":[{"id":"a","name":"A"}]}"#.utf8))
        #expect(old.shared == [.init(id: "a", name: "A", path: nil, except: [])])
        #expect(old.removals == [:])
    }

    @Test func anOldFileReadsLaterOnAndDeveloperOff() throws {
        let old = try JSONDecoder().decode(ExtensionShares.self, from: Data(#"{"shared":[{"id":"a","name":"A","except":["x"]}]}"#.utf8))
        #expect(old.shared[0].later)
        #expect(!old.developer)
        var shares = ExtensionShares(developer: true)
        shares.share("a", name: "A", path: nil)
        shares.setLater("a", name: "A", path: nil, on: false, lacking: [])
        let back = try JSONDecoder().decode(ExtensionShares.self, from: JSONEncoder().encode(shares))
        #expect(back == shares)
        #expect(back.developer && !back.shared[0].later)
    }

    @Test func aSpaceMadeOnANewProfileJoinsTheExceptionsWhereLaterIsOff() {
        var shares = ExtensionShares()
        shares.share("adguard", name: "AdGuard", path: nil)
        shares.share("verify", name: "Hush Verify", path: "/tmp/verify")
        shares.setLater("verify", name: "Hush Verify", path: "/tmp/verify", on: false, lacking: [])
        shares.made("s3")
        shares.made("s3")
        #expect(steps(shares, "s3") == [.install(id: "adguard", path: nil)])
        #expect(shares.shared.map(\.except) == [[], ["s3"]])
    }

    @Test func removingEverywhereOwesEverySpaceOutsideTheGroup() {
        var shares = ExtensionShares()
        shares.removeEverywhere("adguard", keep: ["general"], spaces: spaces)
        #expect(shares.removals == ["adguard": ["campus", "work"]])
        #expect(ExtensionPlan.steps(shares, spaces: ["campus", "work"], installed: ["adguard"]).steps == [.uninstall(id: "adguard")])
        shares.share("verify", name: "Hush Verify", path: nil)
        shares.removeEverywhere("verify", keep: spaces, spaces: spaces)
        #expect(!shares.isShared("verify"))
        #expect(shares.removals["verify"] == nil)
    }

    @Test func laterOnForAnUnsharedExtensionLeavesTodaysLackingSpacesWithoutIt() {
        var shares = ExtensionShares()
        shares.setLater("adguard", name: "AdGuard", path: nil, on: true, lacking: ["campus"])
        #expect(shares.shared == [.init(id: "adguard", name: "AdGuard", path: nil, except: ["campus"], later: true)])
        #expect(steps(shares, "campus") == [])
        #expect(steps(shares, "s3") == [.install(id: "adguard", path: nil)])
        shares.setLater("adguard", name: "AdGuard", path: nil, on: false, lacking: [])
        #expect(!shares.shared[0].later)
        shares.setLater("other", name: "Other", path: nil, on: false, lacking: [])
        #expect(!shares.isShared("other"))
    }

    @Test func aGroupWantsASharedExtensionUnlessEverySpaceOfItIsExcepted() {
        var shares = ExtensionShares()
        #expect(!shares.wants("adguard", in: ["general"]))
        shares.share("adguard", name: "AdGuard", path: nil)
        #expect(shares.wants("adguard", in: ["general", "sam"]))
        shares.removed("adguard", from: ["general"], everywhere: false, spaces: spaces)
        #expect(shares.wants("adguard", in: ["general", "sam"]))
        shares.removed("adguard", from: ["sam"], everywhere: false, spaces: spaces)
        #expect(!shares.wants("adguard", in: ["general", "sam"]))
        #expect(!shares.wants("adguard", in: []))
    }
}
