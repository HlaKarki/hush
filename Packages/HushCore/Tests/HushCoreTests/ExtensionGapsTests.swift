import Testing
import HushCore

@Suite struct ExtensionGapsTests {
    @Test func anAskHushCanServeGivesNothing() {
        #expect(ExtensionGaps.lines(permissions: ["storage", "tabs"], keys: []) == [])
        #expect(ExtensionGaps.lines(permissions: ["somethingNew"], keys: ["somethingElse"]) == [])
    }

    @Test func aMissingPermissionGivesItsSentence() {
        #expect(ExtensionGaps.lines(permissions: ["debugger"], keys: []) ==
            ["It attaches a debugger to pages, which Hush can't do, so its page inspection won't work."])
    }

    @Test func eachSentenceComesOnceInTableOrder() {
        let lines = ExtensionGaps.lines(permissions: ["proxy", "tabCapture", "proxy", "desktopCapture"], keys: [])
        #expect(lines.count == 3)
        #expect(lines[0].contains("screen") && lines[1].contains("a tab") && lines[2].contains("proxy"))
    }

    @Test func aManifestKeyMatchesOnlyFromKeys() {
        #expect(ExtensionGaps.lines(permissions: ["side_panel"], keys: []) == [])
        #expect(ExtensionGaps.lines(permissions: [], keys: ["debugger"]) == [])
        #expect(ExtensionGaps.lines(permissions: [], keys: ["side_panel"]) ==
            ["It shows in Chrome's side panel, which Hush lacks, so that panel won't open."])
    }
}
