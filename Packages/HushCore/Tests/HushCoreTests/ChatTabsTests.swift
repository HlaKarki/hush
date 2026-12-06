import Testing
import HushCore

private func tab(_ id: String) -> ChatTab { ChatTab(tab: id, title: "Page \(id)", site: "\(id).example") }

@Suite struct ChatTabsTests {
    @Test func addedTabsJoinInOrderAfterTheOnesHeld() {
        let made = ChatTabs.adding([tab("c"), tab("d")], to: [tab("b")], own: "a")
        #expect(made.tabs == [tab("b"), tab("c"), tab("d")])
        #expect(made.added == 2)
        #expect(made.left == 0)
    }

    @Test func aTabTheChatHoldsIsSkippedAndSoIsItsOwnTab() {
        let made = ChatTabs.adding([tab("a"), tab("b"), tab("c"), tab("c")], to: [tab("b")], own: "a")
        #expect(made.tabs.map(\.tab) == ["b", "c"])
        #expect(made.added == 1)
        #expect(made.left == 0)
    }

    @Test func aChatHoldsEightTabsWithItsOwn() {
        let made = ChatTabs.adding((1...23).map { tab("t\($0)") }, to: [], own: "a")
        #expect(made.tabs.map(\.tab) == ["t1", "t2", "t3", "t4", "t5", "t6", "t7"])
        #expect(made.added == 7)
        #expect(made.left == 16)
    }

    @Test func aChatAskedWithNoTabHoldsEightAddedTabs() {
        let made = ChatTabs.adding((1...23).map { tab("t\($0)") }, to: [], own: nil)
        #expect(made.tabs.count == 8)
        #expect(made.added == 8)
        #expect(made.left == 15)
    }

    @Test func aFullChatTakesNoMore() {
        let held = (1...7).map { tab("t\($0)") }
        let made = ChatTabs.adding([tab("x"), tab("t3"), tab("y")], to: held, own: "a")
        #expect(made.tabs == held)
        #expect(made.added == 0)
        #expect(made.left == 2)
    }

    @Test func aRemovedTabLeavesTheOthersInOrder() {
        #expect(ChatTabs.removing("c", from: [tab("b"), tab("c"), tab("d")]) == [tab("b"), tab("d")])
        #expect(ChatTabs.removing("z", from: [tab("b")]) == [tab("b")])
    }

    @Test func aClosedTabLosesItsChip() {
        #expect(ChatTabs.keeping([tab("b"), tab("c"), tab("d")], open: ["d", "b", "q"]) == [tab("b"), tab("d")])
    }

    @Test func theNoteSaysHowManyOfTheTabsJoined() {
        #expect(ChatTabs.note(added: 2, left: 0) == nil)
        #expect(ChatTabs.note(added: 7, left: 16) == "Added the first 7 of 23 tabs")
        #expect(ChatTabs.note(added: 1, left: 3) == "Added 1 of 4 tabs")
        #expect(ChatTabs.note(added: 0, left: 2) == "A chat holds up to 8 tabs")
        #expect(ChatTabs.note(added: 0, left: 0) == nil)
    }
}
