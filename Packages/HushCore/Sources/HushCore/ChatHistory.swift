import Foundation

// The title dropdown's chats: the pinned ones, then the local day the user last asked each one, in ChatOrder's order.
public enum ChatHistory {
    public enum Mark: String, Sendable, Equatable {
        case check, needsYou, running, paused, task, unread, failed
    }

    public struct Item: Equatable, Sendable {
        public let name: String
        public let title: String
        public let used: Date
        public let pinned: Bool
        public let mark: Mark?
        // The shown chat takes a check, so the sort keeps its own rank rather than reading the mark.
        public let order: ChatOrder.Group

        public init(name: String, title: String, used: Date, pinned: Bool, mark: Mark?, order: ChatOrder.Group) {
            self.name = name
            self.title = title
            self.used = used
            self.pinned = pinned
            self.mark = mark
            self.order = order
        }
    }

    public struct Group: Equatable, Sendable {
        public let title: String
        public let items: [Item]

        public init(title: String, items: [Item]) {
            self.title = title
            self.items = items
        }
    }

    public static let pinnedTitle = "Pinned"
    public static let todayTitle = "Today"
    public static let yesterdayTitle = "Yesterday"
    public static let earlierTitle = "Earlier"

    public static func groups(_ items: [Item], now: Date, calendar: Calendar) -> [Group] {
        let start = calendar.startOfDay(for: now)
        // A calendar day is 23 or 25 hours across a daylight change, so yesterday counts back one day in the calendar.
        let yesterday = calendar.date(byAdding: .day, value: -1, to: start) ?? start.addingTimeInterval(-86_400)
        var pinned: [Item] = [], today: [Item] = [], past: [Item] = [], earlier: [Item] = []
        for item in items {
            if item.pinned {
                pinned.append(item)
                continue
            }
            let day = calendar.startOfDay(for: item.used)
            if day >= start { today.append(item) } else if day >= yesterday { past.append(item) } else { earlier.append(item) }
        }
        return [(pinnedTitle, pinned), (todayTitle, today), (yesterdayTitle, past), (earlierTitle, earlier)]
            .filter { !$0.1.isEmpty }
            .map { Group(title: $0.0, items: ChatOrder.sorted($0.1, group: \.order, created: \.used)) }
    }

    // A title holds every word the user typed, in any case, so "SEO call" finds "Call with SEO".
    public static func filter(_ items: [Item], query: String) -> [Item] {
        let words = query.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
        guard !words.isEmpty else { return items }
        return items.filter { item in
            let title = item.title.lowercased()
            return words.allSatisfy { title.contains($0) }
        }
    }
}
