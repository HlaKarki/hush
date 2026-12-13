import CoreGraphics
import Testing
import HushCore

@Suite struct ToolbarLayoutTests {
    private func layout(width: CGFloat = 1032, lead: CGFloat = 0, extensions: CGFloat = 0, insecure: ToolbarLayout.Marker? = nil,
                        zoom: CGSize? = nil, store: ToolbarLayout.Marker? = nil, host: CGFloat? = nil) -> ToolbarLayout {
        ToolbarLayout(width: width, lead: lead, extensions: extensions, extensionsFloor: 28, insecure: insecure, zoom: zoom,
                      store: store, fieldHeight: 16, host: host)
    }

    private let marker = ToolbarLayout.Marker(full: 80, compact: 14, height: 16)

    @Test func theButtonsLeadTheAddressAndAskClaudeEndsTheRow() {
        let bar = layout()
        #expect(ToolbarLayout.height == 46)
        #expect([bar.toggle, bar.back, bar.forward, bar.reload] == [6, 40, 74, 108].map { CGRect(x: $0, y: 8, width: 30, height: 30) })
        #expect(bar.ask == CGRect(x: 998, y: 8, width: 30, height: 30))
        #expect(bar.pill == CGRect(x: 146, y: 8, width: 846, height: 30))
        #expect(bar.extensions == nil)
        #expect(bar.field == CGRect(x: 8, y: 7, width: 828, height: 16))
        #expect(bar.insecure == nil && bar.zoom == nil && bar.title == nil)
    }

    @Test func aHiddenSidebarLeavesRoomForTheTrafficLights() {
        let bar = layout(width: 1264, lead: 68)
        #expect(bar.toggle.minX == 74)
        #expect(bar.pill.minX == 214)
        #expect(bar.ask.maxX == 1260)
    }

    @Test func theExtensionIconsSitBetweenTheAddressAndAskClaude() {
        let bar = layout(extensions: 92)
        #expect(bar.extensions == CGRect(x: 900, y: 7, width: 92, height: 32))
        #expect(bar.pill.maxX == 894)
    }

    @Test func theSlotForTheLoneAddButtonStaysAtEveryWidthThatHasRoomForIt() {
        for width in [1032, 424, 256] as [CGFloat] {
            let bar = layout(width: width, extensions: 28)
            #expect(bar.extensions?.width == 28)
            #expect(bar.extensions?.maxX == bar.ask.minX - 6)
        }
    }

    @Test func askClaudeIsAnIconTheSizeOfReloadAtEveryWidth() {
        for width in [1032, 420, 300] as [CGFloat] {
            let bar = layout(width: width)
            #expect(bar.ask == CGRect(x: width - 34, y: 8, width: 30, height: 30))
            #expect(bar.ask.size == bar.reload.size)
        }
    }

    @Test func aNarrowToolbarKeepsOnlyThePuzzleButtonThenShrinksTheAddress() {
        let roomy = layout(width: 444, extensions: 92)
        #expect(roomy.extensions?.width == 92)
        #expect(roomy.pill.width == 160)
        let tight = layout(width: 424, extensions: 92)
        #expect(tight.extensions?.width == 72)
        #expect(tight.pill.width == 160)
        let narrow = layout(width: 256, extensions: 92)
        #expect(narrow.extensions == CGRect(x: 188, y: 7, width: 28, height: 32))
        #expect(narrow.pill == CGRect(x: 146, y: 8, width: 36, height: 30))
        #expect(narrow.ask.maxX == 252)
    }

    @Test func theNotSecureMarkerLeadsTheAddressAndTheBadgesEndIt() {
        let bar = layout(insecure: marker, zoom: CGSize(width: 40, height: 18))
        #expect(bar.insecure == CGRect(x: 6, y: 7, width: 80, height: 16))
        #expect(bar.insecureCompact == false)
        #expect(bar.zoom == CGRect(x: 800, y: 6, width: 40, height: 18))
        #expect(bar.field == CGRect(x: 90, y: 7, width: 702, height: 16))
    }

    @Test func aTightAddressKeepsTheLockAndDropsTheWords() {
        let roomy = layout(width: 382, insecure: marker)
        #expect(roomy.insecureCompact == false)
        let tight = layout(width: 330, insecure: marker, zoom: CGSize(width: 40, height: 18))
        #expect(tight.insecureCompact)
        #expect(tight.insecure == CGRect(x: 6, y: 7, width: 14, height: 16))
        #expect(tight.field.minX == 24)
        #expect(tight.field.maxX == (tight.zoom?.minX ?? 0) - 8)
    }

    @Test func thePageTitleFollowsTheHostWhileItHasRoom() {
        #expect(layout(host: 70).title == CGRect(x: 82, y: 7, width: 754, height: 16))
        #expect(layout(width: 415, host: 70).title?.width == 137)
        #expect(layout(width: 300, host: 70).title == nil)
        #expect(layout(insecure: marker, host: 70).title?.minX == 164)
    }

    @Test func aToolbarTooNarrowForTheAddressGivesItNoWidth() {
        let bar = layout(width: 170, extensions: 92)
        #expect(bar.extensions == nil)
        #expect(bar.pill.width == 0)
        #expect(bar.field.width == 0)
    }

    private let offer = ToolbarLayout.Marker(full: 96, compact: 22, height: 20)

    @Test func theStoreOfferSitsBeforeTheOtherBadges() {
        let alone = layout(store: offer)
        #expect(alone.store == CGRect(x: 744, y: 5, width: 96, height: 20))
        #expect(alone.storeCompact == false)
        #expect(alone.field == CGRect(x: 8, y: 7, width: 728, height: 16))
        let bar = layout(zoom: CGSize(width: 40, height: 18), store: offer)
        #expect(bar.zoom == CGRect(x: 800, y: 6, width: 40, height: 18))
        #expect(bar.store == CGRect(x: 700, y: 5, width: 96, height: 20))
        #expect(bar.field.maxX == 692)
        #expect(layout().store == nil)
    }

    @Test func aTightAddressKeepsTheStoreOffersIconAndDropsItsWords() {
        #expect(layout(width: 400, store: offer).storeCompact == false)
        #expect(layout(width: 400, store: offer).field.width == 96)
        let tight = layout(width: 399, store: offer)
        #expect(tight.storeCompact)
        #expect(tight.store?.width == 22)
        #expect(tight.store?.maxX == tight.pill.width - 6)
        #expect(tight.field.width == 169)
    }
}
