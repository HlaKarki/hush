import Foundation

// One omnibox match from the engine, in Hush's own terms.
public struct Suggestion: Equatable, Sendable {
    public var url: String
    public var text: String
    public var detail: String
    public var kind: String
    public var relevance: Int
    public var canBeDefault: Bool
    // The rest of the address after what the user typed, which the engine sets on the match it would fill in.
    public var inline: String
    public var deletable: Bool

    public init(url: String, text: String, detail: String, kind: String, relevance: Int, canBeDefault: Bool, inline: String = "",
                deletable: Bool = false) {
        self.url = url
        self.text = text
        self.detail = detail
        self.kind = kind
        self.relevance = relevance
        self.canBeDefault = canBeDefault
        self.inline = inline
        self.deletable = deletable
    }
}

public struct TabGroup: Sendable {
    public var space: String
    public var name: String
    public var tabs: [Tab]

    public init(space: String, name: String, tabs: [Tab]) {
        self.space = space
        self.name = name
        self.tabs = tabs
    }
}

// A menu command the bar can run, with its menu and shortcut in the detail.
public struct Command: Equatable, Sendable {
    public var id: String
    public var title: String
    public var detail: String
    // A closed or archived tab Hush can forget, so the user can remove its row like a history row.
    public var deletable: Bool
    public var url: String
    public var keywords: [String]

    public init(id: String, title: String, detail: String, deletable: Bool = false, url: String = "", keywords: [String] = []) {
        self.id = id
        self.title = title
        self.detail = detail
        self.deletable = deletable
        self.url = url
        self.keywords = keywords
    }
}

// A chat's saved steps the bar can run again with no model.
public struct ScriptEntry: Equatable, Sendable {
    public var id: String
    public var title: String
    public var space: String
    public var created: Date
    // Whether a replay that breaks hands its job to Claude.
    public var handoff: Bool
    public var every: ScriptRepeat?
    // When the script's repeat clock last started it, or when the user picked the repeat.
    public var ran: Date?
    // Minutes after local midnight a daily or weekly script runs at.
    public var at: Int?

    public init(id: String, title: String, space: String, created: Date, handoff: Bool = true, every: ScriptRepeat? = nil,
                ran: Date? = nil, at: Int? = nil) {
        self.id = id
        self.title = title
        self.space = space
        self.created = created
        self.handoff = handoff
        self.every = every
        self.ran = ran
        self.at = at
    }
}

public struct CommandRow: Equatable, Sendable {
    public enum Kind: String, Sendable { case search, url, history, tab, command, site, ask, script }
    public enum Action: Equatable, Sendable {
        case open(String)
        case tab(space: String, id: String)
        case command(String)
        // The bar takes this one itself and turns to searching the site with that keyword.
        case site(String)
        case ask(String)
        // A saved script's id.
        case script(String)
    }

    public var kind: Kind
    public var title: String
    public var detail: String
    public var action: Action
    public var inline: String
    public var deletable: Bool
    public var key: String?
    public var host: String
    // The other Space's name when the tab is open there, so Return opens its page here instead.
    public var elsewhere: String?

    public init(kind: Kind, title: String, detail: String, action: Action, inline: String = "", deletable: Bool = false,
                key: String? = nil, host: String = "", elsewhere: String? = nil) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.action = action
        self.inline = inline
        self.deletable = deletable
        self.key = key
        self.host = host
        self.elsewhere = elsewhere
    }
}

public enum CommandRows {
    public static let limit = 8
    public static let tabKey = "⇥"
    private static let tabLimit = 3
    private static let commandLimit = 3
    private static let scriptLimit = 3

    // Return takes the first row, so it is the match the engine allows as the default, the way the omnibox picks it.
    public static func build(text: String, suggestions: [Suggestion], tabs: [TabGroup], commands: [Command] = [],
                             scripts: [ScriptEntry] = [], site: SearchSite? = nil, ask: Bool = false, here: String? = nil,
                             calendar: Calendar = .autoupdatingCurrent) -> [CommandRow] {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        let ranked = ranked(suggestions)
        var rows: [CommandRow] = []
        var rest = ranked
        if let index = rest.firstIndex(where: \.canBeDefault) {
            let match = rest.remove(at: index)
            var top = row(match)
            top.inline = match.inline
            rows.append(top)
        } else if let typed = typed(text) {
            rows.append(typed)
        }
        if let site {
            rows.append(CommandRow(kind: .site, title: "Search \(site.name)", detail: "", action: .site(site.keyword), key: tabKey))
        }
        rows += commands.lazy.filter { command in
            let titleWords = (command.title.lowercased().split(whereSeparator: \.isWhitespace)) + command.keywords.map { Substring($0.lowercased()) }
            return words.allSatisfy { word in titleWords.contains { $0.hasPrefix(word) } }
        }.prefix(commandLimit).map {
            CommandRow(kind: .command, title: $0.title, detail: $0.detail, action: .command($0.id), deletable: $0.deletable,
                       host: host(of: $0.url, title: $0.title))
        }
        // Running the same job again saves another script with its title, so a title shows once, as its newest script.
        var titles = Set<String>()
        rows += scripts.filter { script in
            let title = script.title.lowercased()
            return words.allSatisfy { title.contains($0) }
        }.sorted { $0.created > $1.created }.filter { titles.insert($0.title).inserted }.prefix(scriptLimit).map {
            CommandRow(kind: .script, title: $0.title, detail: ScriptRepeat.detail($0, calendar: calendar), action: .script($0.id),
                       deletable: true)
        }
        // A query that matches most tabs stops at the third match, so it builds three rows instead of hundreds.
        var open: [(url: String, row: CommandRow)] = []
        scan: for group in tabs {
            for tab in group.tabs where matches(tab, words) {
                let away = here != nil && group.space != here
                open.append((url: tab.url, row: CommandRow(kind: .tab, title: tab.label,
                                                           detail: away ? "Open here, also in \(group.name)" : "Switch to tab in \(group.name)",
                                                           action: .tab(space: group.space, id: tab.id), host: host(of: tab.url, title: tab.label),
                                                           elsewhere: away ? group.name : nil)))
                if open.count == tabLimit { break scan }
            }
        }
        rows += open.map(\.row)
        // A page open in this Space is a switch away, so its history row would only open a second copy.
        let pages = Set(open.filter { $0.row.elsewhere == nil }.map { page($0.url) })
        rows += rest.map(row).filter { row in
            guard row.kind == .history, case .open(let url) = row.action else { return true }
            return !pages.contains(page(url))
        }
        rows = Array(rows.prefix(limit))
        // The ask row sits past the cut, so a long list never pushes it out.
        if ask {
            let job = text.trimmingCharacters(in: .whitespaces)
            rows.append(CommandRow(kind: .ask, title: job, detail: "Ask Claude", action: .ask(job)))
        }
        return rows
    }

    // A bar that picks one of the Space's tabs opens no page, so it lists tabs alone, with no typed row.
    public static func pick(text: String, from group: TabGroup, detail: String) -> [CommandRow] {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        var rows: [CommandRow] = []
        for tab in group.tabs where matches(tab, words) {
            rows.append(CommandRow(kind: .tab, title: tab.label, detail: detail, action: .tab(space: group.space, id: tab.id),
                                   host: host(of: tab.url, title: tab.label)))
            if rows.count == limit { break }
        }
        return rows
    }

    private static func matches(_ tab: Tab, _ words: [Substring]) -> Bool {
        let haystack = [tab.name ?? "", tab.title, tab.url].joined(separator: " ").lowercased()
        return words.allSatisfy { haystack.contains($0) }
    }

    private static let recentLimit = 4
    private static let closedLimit = 3

    // With nothing typed the bar lists recent tabs and recently closed ones, so Return, Cmd+K and its keys have a row to act on.
    public static func recent(tabs: TabGroup?, closed: [Command]) -> [CommandRow] {
        var rows: [CommandRow] = []
        if let tabs {
            rows += tabs.tabs.prefix(recentLimit).map { tab in
                CommandRow(kind: .tab, title: tab.label, detail: "Switch to tab in \(tabs.name)",
                           action: .tab(space: tabs.space, id: tab.id), host: host(of: tab.url, title: tab.label))
            }
        }
        rows += closed.prefix(closedLimit).map {
            CommandRow(kind: .command, title: $0.title, detail: $0.detail, action: .command($0.id), deletable: $0.deletable,
                       host: host(of: $0.url, title: $0.title))
        }
        return rows
    }

    // Tab titles often match across sites, so a tab row shows its site after the title unless the title already is the site.
    public static func host(of url: String, title: String) -> String {
        guard let host = URL(string: url)?.host(), !host.isEmpty, host != title else { return "" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // A page keeps its address when its fragment changes, so pages match on the address before the #.
    public static func page(_ url: String) -> Substring {
        url.prefix { $0 != "#" }
    }

    public static func typed(_ text: String) -> CommandRow? {
        guard let parsed = AddressInput.parse(text) else { return nil }
        let shown = text.trimmingCharacters(in: .whitespaces)
        return parsed.search
            ? CommandRow(kind: .search, title: shown, detail: "Google Search", action: .open(parsed.url.absoluteString))
            : CommandRow(kind: .url, title: shown, detail: parsed.url.absoluteString, action: .open(parsed.url.absoluteString))
    }

    // A keyword answer repeats the typed query's URL, so only its other matches follow the typed row.
    public static func site(_ query: String, on site: SearchSite, suggestions: [Suggestion]) -> [CommandRow] {
        guard let url = SiteSearch.url(for: query, on: site)?.absoluteString else { return [] }
        let typed = CommandRow(kind: .search, title: query.trimmingCharacters(in: .whitespaces), detail: "\(site.name) Search",
                               action: .open(url))
        let rest = ranked(suggestions).filter { $0.url != url }.map(row)
        return Array(([typed] + rest).prefix(limit))
    }

    private static func ranked(_ suggestions: [Suggestion]) -> [Suggestion] {
        suggestions.enumerated().sorted { a, b in
            a.element.relevance != b.element.relevance ? a.element.relevance > b.element.relevance : a.offset < b.offset
        }.map(\.element)
    }

    private static func row(_ match: Suggestion) -> CommandRow {
        if match.kind.hasPrefix("search") {
            return CommandRow(kind: .search, title: match.text, detail: match.detail, action: .open(match.url), deletable: match.deletable)
        }
        if match.kind == "url-what-you-typed" {
            return CommandRow(kind: .url, title: match.text, detail: match.url, action: .open(match.url), deletable: match.deletable)
        }
        return CommandRow(kind: .history, title: match.detail.isEmpty ? match.text : match.detail, detail: match.text,
                          action: .open(match.url), deletable: match.deletable)
    }
}

// The engine answers each keystroke in steps, so rows can arrive for text the user has since changed.
public struct CommandBarModel: Sendable {
    public private(set) var rows: [CommandRow] = []
    public private(set) var selected = 0
    public private(set) var typed = ""
    // Set by a delete key, so the bar asks the engine not to fill in until the user types again.
    public private(set) var preventInline = false
    public private(set) var tile: Int?
    public private(set) var tileTotal = 0
    private var rowsText: String?
    private var filled: (text: String, row: CommandRow)?
    // An answer the engine started before a removal still lists the row, so the bar keeps it out until the text changes.
    private var removed: [CommandRow.Action] = []

    public init() {}

    // Tiles show only while the field is empty, so typing hides them without waiting for an answer.
    public var tiles: Int { typed.trimmingCharacters(in: .whitespaces).isEmpty ? tileTotal : 0 }

    // The rest of the filled-in address after what the user typed, shown selected in the field.
    public var fill: String {
        guard let filled, filled.text.count > typed.count, filled.text.lowercased().hasPrefix(typed.lowercased()) else { return "" }
        return String(filled.text.dropFirst(typed.count))
    }

    public mutating func reset() {
        rows = []
        selected = 0
        tile = nil
        tileTotal = 0
        rowsText = nil
        typed = ""
        preventInline = false
        filled = nil
        removed = []
    }

    public mutating func edit(_ text: String, deleting: Bool) {
        if text != typed { removed = [] }
        typed = text
        if tiles == 0 { tile = nil }
        preventInline = deleting
        if deleting || fill.isEmpty { filled = nil }
    }

    // Returns false when the rows are for text the user has since changed, and keeps the old rows.
    public mutating func show(_ next: [CommandRow], for built: String, tiles count: Int = 0) -> Bool {
        guard built == typed else { return false }
        setTiles(count)
        // The typed row can share a removed page's URL, and it stays since the user can't remove it.
        var next = next.filter { !($0.deletable && removed.contains($0.action)) }
        if let top = next.first, !top.inline.isEmpty {
            // Rows asked for before a delete key still fill in, so they would undo the delete.
            guard !preventInline else { return false }
            filled = (built + top.inline, top)
        } else if let filled, !fill.isEmpty {
            next = Array(([filled.row] + next.filter { $0.action != filled.row.action }).prefix(CommandRows.limit))
        }
        let kept = selected > 0 && rows.indices.contains(selected) ? next.firstIndex { $0.action == rows[selected].action } : nil
        rows = next
        selected = kept ?? 0
        rowsText = built
        return true
    }

    // Nil when the selected row is one the engine can't forget, so the key edits the text instead.
    public mutating func remove() -> CommandRow? {
        guard rows.indices.contains(selected), rows[selected].deletable else { return nil }
        let row = rows.remove(at: selected)
        removed.append(row.action)
        if filled?.row.action == row.action { filled = nil }
        selected = min(selected, max(rows.count - 1, 0))
        return row
    }

    // The removed page's other rows, such as its Recently Closed row, which stay out like a removed row.
    public mutating func hide(_ actions: [CommandRow.Action]) {
        let kept = rows.indices.contains(selected) ? rows[selected].action : nil
        rows.removeAll { $0.deletable && actions.contains($0.action) }
        removed += actions
        if let filled, actions.contains(filled.row.action) { self.filled = nil }
        selected = kept.flatMap { kept in rows.firstIndex { $0.action == kept } } ?? min(selected, max(rows.count - 1, 0))
    }

    // Nil when no fill shows or the selection left the filled row, so Tab steps through the rows instead.
    public mutating func accept() -> String? {
        guard selected == 0, !fill.isEmpty else { return nil }
        typed += fill
        filled = nil
        preventInline = false
        removed = []
        return typed
    }

    public mutating func move(by step: Int) {
        if tile != nil, step > 0 {
            moveDown()
            return
        }
        tile = nil
        guard !rows.isEmpty else { return }
        selected = (selected + step + rows.count) % rows.count
    }

    public mutating func select(_ index: Int) {
        if rows.indices.contains(index) {
            selected = index
            tile = nil
        }
    }

    // The bar lays out how many tiles fit, so a resize can change the count while the rows stay.
    public mutating func setTiles(_ count: Int) {
        tileTotal = count
        if let tile, tile >= tiles { self.tile = nil }
    }

    public mutating func moveUp() {
        if tile == nil, tiles > 0, selected == 0 {
            tile = 0
        } else if tile == nil {
            move(by: -1)
        }
    }

    public mutating func moveDown() {
        if tile != nil {
            tile = nil
            selected = 0
        } else {
            move(by: 1)
        }
    }

    // False while the selection is on a row, so the field keeps the arrow to move its caret.
    public mutating func moveAlong(by step: Int) -> Bool {
        guard let current = tile else { return false }
        tile = min(max(current + step, 0), tiles - 1)
        return true
    }

    public mutating func selectTile(_ index: Int) {
        if (0..<tiles).contains(index) { tile = index }
    }

    // Nil when the rows were built for older text, so the caller opens what the user typed instead.
    public func choice() -> CommandRow? {
        tile == nil && rowsText == typed && rows.indices.contains(selected) ? rows[selected] : nil
    }
}
