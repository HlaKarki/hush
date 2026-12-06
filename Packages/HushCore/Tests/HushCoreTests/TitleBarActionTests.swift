import Testing
import HushCore

@Suite struct TitleBarActionTests {
    @Test func eachSystemChoiceMapsToItsAction() {
        #expect(TitleBarAction.from(action: "Maximize", legacyMinimize: false) == .zoom)
        #expect(TitleBarAction.from(action: "Fill", legacyMinimize: false) == .zoom)
        #expect(TitleBarAction.from(action: "Minimize", legacyMinimize: false) == .minimize)
        #expect(TitleBarAction.from(action: "None", legacyMinimize: true) == .none)
    }

    // A Mac whose setting was never changed has no AppleActionOnDoubleClick, and macOS zooms there unless the old key asks to minimize.
    @Test func anUnsetChoiceZoomsUnlessTheOldKeyMinimizes() {
        #expect(TitleBarAction.from(action: nil, legacyMinimize: false) == .zoom)
        #expect(TitleBarAction.from(action: nil, legacyMinimize: true) == .minimize)
        #expect(TitleBarAction.from(action: "Maximize", legacyMinimize: true) == .zoom)
    }
}
