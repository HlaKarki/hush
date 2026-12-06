import Foundation

// What the command bar can do with a row. Cmd+K lists them, and each kind's key works without the list.
public struct CommandAction: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case choose, jump, split, copy, remove

        // Remove takes Raycast's Ctrl+X, since external keyboards keep Fn to themselves and never send Shift+Fn+Delete.
        public var shortcut: String {
            switch self {
            case .choose: "↩"
            case .jump: "⌥↩"
            case .split: "⌘↩"
            case .copy: "⇧⌘C"
            case .remove: "⌃X"
            }
        }
    }

    public let kind: Kind
    public let title: String
    // Why the row can't take this action, shown in a toast, or nil when it can.
    public let blocked: String?
    public var shortcut: String { kind.shortcut }

    public init(kind: Kind, title: String, blocked: String? = nil) {
        self.kind = kind
        self.title = title
        self.blocked = blocked
    }

    // Every row lists every action in the same order, so a blocked one still teaches its key and the list never shifts.
    // A bar opened for one job does that job on Return, so it names the main action itself.
    public static func list(for row: CommandRow, splitBlock: String?, canCopy: Bool, choose: String? = nil) -> [CommandAction] {
        let remove: String? = row.deletable ? nil
            : row.kind == .tab ? "Open tabs leave the list when you close them" : "Only history rows can be removed"
        return [
            CommandAction(kind: .choose, title: choose ?? chooseTitle(row)),
            CommandAction(kind: .jump, title: "Switch to Tab in \(row.elsewhere ?? "Its Space")",
                          blocked: row.elsewhere == nil ? "Only a tab open in another Space switches there"
                              : choose != nil ? "This bar adds a tab to the chat" : nil),
            CommandAction(kind: .split, title: row.kind == .tab ? "Add to Split View" : "Open in Split View", blocked: splitBlock),
            CommandAction(kind: .copy, title: "Copy Link", blocked: canCopy ? nil : "This row has no link to copy"),
            CommandAction(kind: .remove, title: removeTitle(row), blocked: remove),
        ]
    }

    public static func removeTitle(_ row: CommandRow) -> String {
        row.kind == .script ? "Remove Script" : "Remove from History"
    }

    private static func chooseTitle(_ row: CommandRow) -> String {
        switch row.action {
        case .open: row.kind == .search ? "Search" : "Open"
        case .tab: row.elsewhere == nil ? "Switch to Tab" : "Open Here"
        // Only closed and archived tab commands can be removed, and those bring a tab back.
        case .command: row.deletable ? "Reopen Tab" : "Run Command"
        case .site: row.title
        case .ask: "Ask Claude"
        case .script: "Run Script"
        }
    }
}
