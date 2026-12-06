import Foundation

// The title dropdown's order inside each group: running chats and tasks first, then those that need the user, then finished ones, newest first in each.
public enum ChatOrder {
    public enum Group: Int, Sendable {
        case running, needsYou, finished
    }

    public static func sorted<T>(_ items: [T], group: (T) -> Group, created: (T) -> Date) -> [T] {
        items.enumerated().sorted { a, b in
            let (ga, gb) = (group(a.element), group(b.element))
            if ga != gb { return ga.rawValue < gb.rawValue }
            let (ca, cb) = (created(a.element), created(b.element))
            return ca != cb ? ca > cb : a.offset > b.offset
        }.map(\.element)
    }
}
