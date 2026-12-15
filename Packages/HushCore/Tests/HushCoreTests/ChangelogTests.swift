import Foundation
import Testing
import HushCore

@Suite struct ChangelogTests {
    private let sample = """
    # Changelog

    Intro paragraph that ends in a colon:

    ## 2026-12-15

    ### Fixed

    - A `code` fix.

    ## 2026-12-13

    ### Added

    Screen size mode:

    - First.
    - Second.

    Extensions:

    - Third.

    ### Changed

    - Fourth.
    """

    @Test func theParserReadsReleaseKindGroupAndBullet() {
        let lines = Changelog.parse(sample)
        #expect(lines.map(\.text) == ["A `code` fix.", "First.", "Second.", "Third.", "Fourth."])
        #expect(lines[0] == ChangelogLine(release: "2026-12-15", kind: "Fixed", group: nil, text: "A `code` fix."))
        #expect(lines[1] == ChangelogLine(release: "2026-12-13", kind: "Added", group: "Screen size mode", text: "First."))
        #expect(lines[3].group == "Extensions")
        #expect(lines[4] == ChangelogLine(release: "2026-12-13", kind: "Changed", group: nil, text: "Fourth."))
    }

    @Test func textTheParserDoesNotKnowIsIgnored() {
        #expect(Changelog.parse("") == [])
        #expect(Changelog.parse("# Changelog\n\nOnly an intro:\n") == [])
        #expect(Changelog.parse("## 2026-01-01\n\nStray:\n\n### Added\n\n-\n- ok\n").map(\.text) == ["ok"])
    }

    @Test func theRealChangelogKeepsEveryBullet() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let markdown = try String(contentsOf: root.appending(path: "CHANGELOG.md"), encoding: .utf8)
        let bullets = markdown.split(separator: "\n").filter { $0.hasPrefix("- ") }.count
        let lines = Changelog.parse(markdown)
        #expect(bullets > 0)
        #expect(lines.count == bullets)
        #expect(lines.allSatisfy { !$0.release.isEmpty && !$0.kind.isEmpty })
    }

    private func lines(_ count: Int, release: String = "r", group: String? = nil) -> [ChangelogLine] {
        (1...count).map { ChangelogLine(release: release, kind: "Added", group: group, text: "line \($0)") }
    }

    @Test func aFirstLaunchSeesEverythingAndWritesThemAll() {
        let all = lines(4)
        let result = WhatsNew.unseen(all, seen: nil, firstLaunch: true)
        #expect(result.headlines == [])
        #expect(result.more == 0)
        #expect(result.baseline == Set(all.map(\.text)))
    }

    @Test func anOlderHushSeesEveryLineButTheNewestReleasesOnes() {
        let all = [ChangelogLine(release: "new", kind: "Fixed", group: nil, text: "a `b` fix")]
            + [ChangelogLine(release: "old", kind: "Fixed", group: nil, text: "old fix")]
        let result = WhatsNew.unseen(all, seen: nil, firstLaunch: false)
        #expect(result.headlines == ["a b fix"])
        #expect(result.baseline == ["old fix"])
    }

    @Test func aPartialRecordShowsTheLinesItLacksAndWritesNothing() {
        let all = lines(2) + [ChangelogLine(release: "r", kind: "Added", group: "Group", text: "g1"),
                              ChangelogLine(release: "r", kind: "Added", group: "Group", text: "g2")]
        let result = WhatsNew.unseen(all, seen: ["line 1"], firstLaunch: false)
        #expect(result.headlines == ["line 2", "Group"])
        #expect(result.more == 0)
        #expect(result.baseline == nil)
        #expect(WhatsNew.unseen(all, seen: Set(all.map(\.text)), firstLaunch: false).headlines == [])
    }

    @Test func atMostThreeHeadlinesShowAndTheRestCount() {
        let result = WhatsNew.unseen(lines(5), seen: [], firstLaunch: false)
        #expect(result.headlines == ["line 1", "line 2", "line 3"])
        #expect(result.more == 2)
    }
}
