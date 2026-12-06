import Foundation
import Testing
import HushCore

@Suite struct ChatOrderTests {
    struct Item: Equatable {
        let name: String
        let group: ChatOrder.Group
        let created: Double
    }

    private func sorted(_ items: [Item]) -> [String] {
        ChatOrder.sorted(items, group: \.group, created: { Date(timeIntervalSince1970: $0.created) }).map(\.name)
    }

    @Test func runningComesFirstThenNeedsYouThenFinishedWithTheNewestFirstInEach() {
        let items = [
            Item(name: "old done", group: .finished, created: 1),
            Item(name: "old running", group: .running, created: 2),
            Item(name: "waiting", group: .needsYou, created: 3),
            Item(name: "new done", group: .finished, created: 4),
            Item(name: "new running", group: .running, created: 5),
        ]
        #expect(sorted(items) == ["new running", "old running", "waiting", "new done", "old done"])
        #expect(sorted([]) == [])
    }

    @Test func itemsStartedAtTheSameMomentListTheLaterOneFirst() {
        let items = [Item(name: "first", group: .finished, created: 7), Item(name: "second", group: .finished, created: 7)]
        #expect(sorted(items) == ["second", "first"])
    }
}
