import Testing
import HushCore

@Suite struct FollowUpRouteTests {
    @Test func anOpenLendableTabTakesTheReply() {
        #expect(FollowUpRoute.of(tabOpen: true, lendable: true, pageShown: true, alreadyShown: false) == .origin)
        #expect(FollowUpRoute.of(tabOpen: true, lendable: true, pageShown: false, alreadyShown: false) == .origin)
    }

    @Test func anOpenTabWhoseSpaceHasntOpenedIsShownFirstOnce() {
        #expect(FollowUpRoute.of(tabOpen: true, lendable: false, pageShown: true, alreadyShown: false) == .showFirst)
        #expect(FollowUpRoute.of(tabOpen: true, lendable: false, pageShown: true, alreadyShown: true) == .none)
        #expect(FollowUpRoute.of(tabOpen: true, lendable: false, pageShown: false, alreadyShown: true) == .none)
    }

    @Test func aClosedTabMovesTheChatToTheShownPage() {
        #expect(FollowUpRoute.of(tabOpen: false, lendable: false, pageShown: true, alreadyShown: false) == .shown)
        #expect(FollowUpRoute.of(tabOpen: false, lendable: false, pageShown: true, alreadyShown: true) == .shown)
    }

    @Test func aClosedTabWithNoPageShownHasNothingToSendTo() {
        #expect(FollowUpRoute.of(tabOpen: false, lendable: false, pageShown: false, alreadyShown: false) == .none)
    }
}
