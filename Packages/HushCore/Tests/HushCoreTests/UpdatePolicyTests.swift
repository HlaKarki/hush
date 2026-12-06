import Testing
import HushCore

@Suite struct UpdatePolicyTests {
    private func presence(active: Bool = false, shown: Bool = false, unseenFor: Double = 0, idleFor: Double = 0) -> UpdatePolicy.Presence {
        .init(active: active, shown: shown, unseenFor: unseenFor, idleFor: idleFor)
    }

    @Test func aBusyHushWaitsHoweverLongTheUserIsAway() {
        let away = presence(unseenFor: 3600, idleFor: 3600)
        #expect(UpdatePolicy.decide(busy: ["a download is running", "sound is playing"], away) == .wait("a download is running"))
        #expect(UpdatePolicy.decide(busy: [], away) == .apply(.hidden))
    }

    @Test func windowsOffScreenForAMinuteRestartHiddenWhileTheUserWorksElsewhere() {
        #expect(UpdatePolicy.decide(busy: [], presence(unseenFor: 60, idleFor: 0)) == .apply(.hidden))
        #expect(UpdatePolicy.decide(busy: [], presence(unseenFor: 59, idleFor: 0)) == .wait("the user is using the Mac"))
    }

    @Test func aWindowOnScreenWaitsUntilNobodyTouchedTheMacForFifteenMinutes() {
        #expect(UpdatePolicy.decide(busy: [], presence(shown: true, idleFor: 899)) == .wait("the user is using the Mac"))
        #expect(UpdatePolicy.decide(busy: [], presence(shown: true, idleFor: 900)) == .apply(.background))
    }

    @Test func hushInFrontComesBackInFront() {
        #expect(UpdatePolicy.decide(busy: [], presence(active: true, shown: true, idleFor: 900)) == .apply(.front))
        // A front app whose window is minimized still has the user in it, so the off-screen rule doesn't apply.
        #expect(UpdatePolicy.decide(busy: [], presence(active: true, unseenFor: 600, idleFor: 10)) == .wait("the user is using the Mac"))
        #expect(UpdatePolicy.decide(busy: [], presence(active: true, unseenFor: 600, idleFor: 900)) == .apply(.front))
    }

    @Test func textTypedIntoAPageInTheLastHourWaits() {
        let away = presence(unseenFor: 3600, idleFor: 3600)
        #expect(UpdatePolicy.decide(busy: [], typedAgo: 3599, away) == .wait("text was typed into a page"))
        #expect(UpdatePolicy.decide(busy: [], typedAgo: 3600, away) == .apply(.hidden))
        #expect(UpdatePolicy.decide(busy: ["sound is playing"], typedAgo: 10, away) == .wait("sound is playing"))
    }
}
