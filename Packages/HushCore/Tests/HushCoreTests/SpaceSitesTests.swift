import Foundation
import Testing
import HushCore

@Suite struct SpaceSitesTests {
    private let day = 86400.0
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * day) }

    @Test func aSiteNamesTheOtherSpacesThatUsedItNewestFirst() {
        var sites = SpaceSites()
        let noted = [sites.note("github.com", in: "general", at: ago(9)), sites.note("github.com", in: "work", at: ago(2)),
                     sites.note("github.com", in: "sam", at: ago(1)), sites.note("example.org", in: "campus", at: ago(1))]
        #expect(noted == [true, true, true, true])
        #expect(sites.holders(of: "github.com", besides: ["sam"])
                == [.init(space: "work", last: ago(2)), .init(space: "general", last: ago(9))])
        #expect(sites.holders(of: "never.example", besides: ["sam"]).isEmpty)
    }

    // A Space on the task's own profile already has the task's sign-ins, so it never counts as holding a site elsewhere.
    @Test func spacesOnTheTasksProfileAreLeftOut() {
        var sites = SpaceSites()
        _ = sites.note("github.com", in: "general", at: ago(9))
        _ = sites.note("github.com", in: "work", at: ago(2))
        #expect(sites.holders(of: "github.com", besides: ["sam", "work"]) == [.init(space: "general", last: ago(9))])
    }

    @Test func aSiteMatchesItsSubdomainsAndItsParentsButNoSibling() {
        var sites = SpaceSites()
        _ = sites.note("accounts.google.com", in: "general", at: ago(3))
        _ = sites.note("linear.app", in: "work", at: ago(4))
        _ = sites.note("notgithub.com", in: "work", at: ago(1))
        _ = sites.note("b.example.com", in: "work", at: ago(1))
        #expect(sites.holders(of: "google.com", besides: ["sam"]).map(\.space) == ["general"])
        #expect(sites.holders(of: "app.linear.app", besides: ["sam"]).map(\.space) == ["work"])
        #expect(sites.holders(of: "github.com", besides: ["sam"]).isEmpty)
        #expect(sites.holders(of: "a.example.com", besides: ["sam"]).isEmpty)
    }

    @Test func theNewestMatchingHostGivesASpaceItsTime() {
        var sites = SpaceSites()
        _ = sites.note("mail.google.com", in: "general", at: ago(8))
        _ = sites.note("docs.google.com", in: "general", at: ago(2))
        #expect(sites.holders(of: "google.com", besides: ["sam"]) == [.init(space: "general", last: ago(2))])
        #expect(sites.last(of: "google.com", in: "general") == ago(2))
        #expect(sites.last(of: "google.com", in: "sam") == nil)
    }

    @Test func aRepeatVisitWithinTheHourChangesNothing() {
        var sites = SpaceSites()
        let first = sites.note("GitHub.com", in: "general", at: ago(1))
        let before = sites
        let soon = sites.note("github.com", in: "general", at: ago(1).addingTimeInterval(3599))
        #expect(first && !soon)
        #expect(sites == before)
        let later = sites.note("github.com", in: "general", at: ago(1).addingTimeInterval(3600))
        let older = sites.note("github.com", in: "general", at: ago(5))
        let blank = sites.note("", in: "general", at: now)
        #expect(later && !older && !blank)
        #expect(sites.holders(of: "github.com", besides: ["x"]) == [.init(space: "general", last: ago(1).addingTimeInterval(3600))])
    }

    @Test func onlyAWebAddressHasAHost() {
        #expect(SpaceSites.host(of: URL(string: "https://Docs.Google.com/a?b")!) == "docs.google.com")
        #expect(SpaceSites.host(of: URL(string: "http://127.0.0.1:5000/x")!) == "127.0.0.1")
        #expect(SpaceSites.host(of: URL(string: "about:blank")!) == nil)
        #expect(SpaceSites.host(of: URL(string: "chrome-extension://abcdef/popup.html")!) == nil)
        #expect(SpaceSites.host(of: URL(string: "file:///tmp/a.html")!) == nil)
    }

    @Test func anAllowedEntryGivesItsHost() {
        #expect(SpaceSites.host(ofAllowed: "example.edu") == "example.edu")
        #expect(SpaceSites.host(ofAllowed: " *.EXAMPLE.edu ") == "example.edu")
        #expect(SpaceSites.host(ofAllowed: "https://example.edu:8443") == "example.edu")
        #expect(SpaceSites.host(ofAllowed: "http://127.0.0.1:5000") == "127.0.0.1")
        #expect(SpaceSites.host(ofAllowed: "*") == nil)
        #expect(SpaceSites.host(ofAllowed: "") == nil)
    }

    @Test func aHistoryFillKeepsTheNewestTimeAndMarksTheSpace() {
        var sites = SpaceSites()
        _ = sites.note("github.com", in: "general", at: ago(2))
        sites.merge([("github.com", ago(30)), ("Linear.app", ago(5)), ("linear.app", ago(7)), ("", ago(1))], into: "general", now: now)
        #expect(sites.filled == ["general"])
        #expect(sites.holders(of: "github.com", besides: ["x"]) == [.init(space: "general", last: ago(2))])
        #expect(sites.holders(of: "linear.app", besides: ["x"]) == [.init(space: "general", last: ago(5))])
        sites.merge([], into: "general", now: now)
        sites.merge([], into: "a", now: now)
        #expect(sites.filled == ["a", "general"])
    }

    @Test func aFillDropsOldHostsAndKeepsTheNewestWhenASpaceHasTooMany() {
        var sites = SpaceSites()
        _ = sites.note("old.example", in: "general", at: ago(SpaceSites.keepDays + 1))
        let many = (0..<(SpaceSites.keepHosts + 10)).map { (host: "h\($0).example", last: ago(Double($0) / 100)) }
        sites.merge(many, into: "general", now: now)
        #expect(sites.spaces["general"]?.count == SpaceSites.keepHosts)
        #expect(sites.holders(of: "old.example", besides: ["x"]).isEmpty)
        #expect(sites.holders(of: "h0.example", besides: ["x"]).count == 1)
        #expect(sites.holders(of: "h\(SpaceSites.keepHosts + 9).example", besides: ["x"]).isEmpty)
    }

    @Test func aDeletedSpaceIsForgotten() {
        var sites = SpaceSites()
        _ = sites.note("github.com", in: "work", at: ago(1))
        sites.merge([], into: "work", now: now)
        sites.drop("work")
        #expect(sites == SpaceSites())
    }

    @Test func theFileKeepsEverything() throws {
        var sites = SpaceSites()
        _ = sites.note("github.com", in: "work", at: ago(1))
        sites.merge([("a.example", ago(3))], into: "general", now: now)
        let data = try JSONEncoder().encode(sites)
        #expect(try JSONDecoder().decode(SpaceSites.self, from: data) == sites)
    }
}
