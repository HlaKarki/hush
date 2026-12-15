import Foundation
import Testing
import HushCore

private func match(_ kind: String, _ url: String, text: String, detail: String = "", relevance: Int,
                   canBeDefault: Bool = false, inline: String = "", deletable: Bool = false) -> Suggestion {
    Suggestion(url: url, text: text, detail: detail, kind: kind, relevance: relevance, canBeDefault: canBeDefault, inline: inline,
               deletable: deletable)
}

@Suite struct CommandRowsTests {
    @Test func aBarThatPicksATabListsOnlyTabsAndNoTypedRow() {
        let tabs = (1...10).map { Tab(id: "t\($0)", url: "https://t\($0).test/docs", title: $0 == 3 ? "Pricing" : "Tab \($0)") }
        let group = TabGroup(space: "general", name: "General", tabs: tabs)
        let all = CommandRows.pick(text: " ", from: group, detail: "Add to chat")
        #expect(all.map(\.title) == ["Tab 1", "Tab 2", "Pricing", "Tab 4", "Tab 5", "Tab 6", "Tab 7", "Tab 8"])
        #expect(all[0] == CommandRow(kind: .tab, title: "Tab 1", detail: "Add to chat", action: .tab(space: "general", id: "t1"), host: "t1.test"))
        #expect(CommandRows.pick(text: "pric", from: group, detail: "Add to chat").map(\.title) == ["Pricing"])
        #expect(CommandRows.pick(text: "t1 docs", from: group, detail: "Add to chat").map(\.title) == ["Tab 1", "Tab 10"])
        #expect(CommandRows.pick(text: "example.com", from: group, detail: "Add to chat").isEmpty)
    }

    @Test func anEmptyBarListsRecentTabsThenRecentlyClosedOnesWithinTheirLimits() {
        let tabs = (1...6).map { Tab(id: "t\($0)", url: "https://t\($0).test/", title: "Tab \($0)") }
        let closed = (1...5).map { Command(id: "c\($0)", title: "Closed \($0)", detail: "Recently Closed", deletable: true) }
        let rows = CommandRows.recent(tabs: TabGroup(space: "general", name: "General", tabs: tabs), closed: closed)
        #expect(rows.map { $0.title } == ["Tab 1", "Tab 2", "Tab 3", "Tab 4", "Closed 1", "Closed 2", "Closed 3"])
        #expect(rows[0] == CommandRow(kind: .tab, title: "Tab 1", detail: "Switch to tab in General", action: .tab(space: "general", id: "t1"),
                                      host: "t1.test"))
        #expect(rows[4] == CommandRow(kind: .command, title: "Closed 1", detail: "Recently Closed", action: .command("c1"), deletable: true))
        #expect(CommandRows.recent(tabs: nil, closed: []).isEmpty)

        let same = TabGroup(space: "general", name: "General", tabs: [
            Tab(id: "v", url: "https://www.vercel.com/dash", title: "Dashboard"), Tab(id: "n", url: "https://dash.cloudflare.com/", title: ""),
        ])
        let gone = [Command(id: "s", title: "Dashboard", detail: "Recently Closed", deletable: true, url: "https://dashboard.stripe.com/")]
        #expect(CommandRows.recent(tabs: same, closed: gone).map(\.host) == ["vercel.com", "", "dashboard.stripe.com"])
        #expect(CommandRows.build(text: "dash", suggestions: [], tabs: [same], commands: gone).filter { $0.kind != .search }.map(\.host)
            == ["dashboard.stripe.com", "vercel.com", ""])
    }

    // Suggestions for "late" after one visit to /late: unsorted, and the history match can't be the default.
    private let late = [
        match("search-what-you-typed", "https://www.google.com/search?q=late", text: "late", detail: "Google Search",
              relevance: 971, canBeDefault: true),
        match("search-suggest", "https://www.google.com/search?q=latex", text: "latex", relevance: 601),
        match("history-url", "http://127.0.0.1:5000/late", text: "127.0.0.1:5000/late", detail: "Late title", relevance: 1094),
    ]

    @Test func theDefaultMatchLeadsAndTheRestFollowByRelevance() {
        let rows = CommandRows.build(text: "late", suggestions: late, tabs: [])
        #expect(rows.map(\.action) == [.open("https://www.google.com/search?q=late"), .open("http://127.0.0.1:5000/late"),
                                       .open("https://www.google.com/search?q=latex")])
        #expect(rows.map(\.kind) == [.search, .history, .search])
        #expect(rows[1].title == "Late title")
        #expect(rows[1].detail == "127.0.0.1:5000/late")
    }

    @Test func onlyTheDefaultRowCarriesItsInlineText() {
        let git = [
            match("history-url", "https://gitlab.com/", text: "gitlab.com", relevance: 900, inline: "lab.com"),
            match("history-url", "https://github.com/", text: "github.com", detail: "GitHub", relevance: 1410, canBeDefault: true,
                  inline: "hub.com"),
        ]
        #expect(CommandRows.build(text: "git", suggestions: git, tabs: []).map(\.inline) == ["hub.com", ""])
    }

    @Test func aHistoryRowGivesWayToTheOpenTabOfItsPage() {
        let open = TabGroup(space: "campus", name: "Campus", tabs: [
            Tab(id: "c", url: "https://canvas.test/courses#grades", title: "Canvas Courses"),
            Tab(id: "p", url: "https://canvas.test/people", title: "Canvas People"),
        ])
        let history = [
            match("search-what-you-typed", "https://www.google.com/search?q=canvas", text: "canvas", detail: "Google Search",
                  relevance: 1000, canBeDefault: true),
            match("history-url", "https://canvas.test/courses", text: "canvas.test/courses", detail: "Courses", relevance: 900),
            match("history-url", "https://canvas.test/people", text: "canvas.test/people", detail: "People", relevance: 850),
            match("history-url", "https://canvas.test/inbox", text: "canvas.test/inbox", detail: "Inbox", relevance: 800),
        ]
        #expect(CommandRows.build(text: "canvas", suggestions: history, tabs: [open]).map(\.action) == [
            .open("https://www.google.com/search?q=canvas"), .tab(space: "campus", id: "c"), .tab(space: "campus", id: "p"),
            .open("https://canvas.test/inbox"),
        ])

        var filled = history
        filled[1].canBeDefault = true
        filled[1].relevance = 1100
        #expect(CommandRows.build(text: "canvas", suggestions: filled, tabs: [open]).map(\.action) == [
            .open("https://canvas.test/courses"), .tab(space: "campus", id: "c"), .tab(space: "campus", id: "p"),
            .open("https://www.google.com/search?q=canvas"), .open("https://canvas.test/inbox"),
        ])
    }

    @Test func anotherSpacesTabOpensHereAndKeepsItsHistoryRow() {
        let tabs = [
            TabGroup(space: "general", name: "General", tabs: [Tab(id: "g", url: "https://canvas.test/people", title: "Canvas People")]),
            TabGroup(space: "campus", name: "Campus", tabs: [Tab(id: "c", url: "https://canvas.test/courses", title: "Canvas Courses")]),
        ]
        let history = [
            match("history-url", "https://canvas.test/courses", text: "canvas.test/courses", detail: "Courses", relevance: 900),
            match("history-url", "https://canvas.test/people", text: "canvas.test/people", detail: "People", relevance: 850),
        ]
        let rows = CommandRows.build(text: "canvas", suggestions: history, tabs: tabs, here: "general")
        #expect(rows.dropFirst().map(\.action) == [
            .tab(space: "general", id: "g"), .tab(space: "campus", id: "c"), .open("https://canvas.test/courses"),
        ])
        #expect(rows[1].detail == "Switch to tab in General")
        #expect(rows[1].elsewhere == nil)
        #expect(rows[2].detail == "Open here, also in Campus")
        #expect(rows[2].elsewhere == "Campus")
    }

    @Test func openTabsStopAtThreeInGroupAndTabOrder() {
        let general = TabGroup(space: "general", name: "General", tabs: (1...2).map { Tab(id: "g\($0)", url: "https://g.test/\($0)", title: "Doc \($0)") })
        let campus = TabGroup(space: "campus", name: "Campus", tabs: (1...5).map { Tab(id: "u\($0)", url: "https://u.test/\($0)", title: "Doc \($0)") })
        let rows = CommandRows.build(text: "doc", suggestions: [], tabs: [general, campus])
        #expect(rows.filter { $0.kind == .tab }.map(\.action) == [.tab(space: "general", id: "g1"), .tab(space: "general", id: "g2"), .tab(space: "campus", id: "u1")])
    }

    @Test func aScriptTitleShowsOnceAsItsNewestRun() {
        let old = ScriptEntry(id: "old", title: "Check grades", space: "campus", created: Date(timeIntervalSince1970: 100))
        let new = ScriptEntry(id: "new", title: "Check grades", space: "campus", created: Date(timeIntervalSince1970: 200))
        let rows = CommandRows.build(text: "grades", suggestions: [], tabs: [], scripts: [old, new])
        #expect(rows.filter { $0.kind == .script }.map(\.action) == [.script("new")])
    }

    private let youtube = SearchSite(name: "YouTube", keyword: "youtube.com",
                                     template: "https://www.youtube.com/results?search_query=%7BsearchTerms%7D")

    @Test func aMatchedSiteRowComesRightAfterTheTopRow() {
        let rows = CommandRows.build(text: "late", suggestions: late, tabs: [], site: youtube)
        #expect(rows.map(\.kind) == [.search, .site, .history, .search])
        #expect(rows[1] == CommandRow(kind: .site, title: "Search YouTube", detail: "", action: .site("youtube.com"), key: "⇥"))
        #expect(CommandRows.build(text: "late", suggestions: late, tabs: []).map(\.kind) == [.search, .history, .search])
    }

    @Test func siteSearchRowsLeadWithTheTypedQuery() {
        let keyword = [
            match("search-other-engine", "https://www.youtube.com/results?search_query=cats+and+dogs", text: "cats and dogs",
                  relevance: 1300, canBeDefault: true),
            match("search-suggest", "https://www.youtube.com/results?search_query=cats+and+dogs+memes",
                  text: "cats and dogs memes", relevance: 600),
        ]
        let rows = CommandRows.site("cats and dogs", on: youtube, suggestions: keyword)
        #expect(rows.map(\.action) == [.open("https://www.youtube.com/results?search_query=cats+and+dogs"),
                                       .open("https://www.youtube.com/results?search_query=cats+and+dogs+memes")])
        #expect(rows[0] == CommandRow(kind: .search, title: "cats and dogs", detail: "YouTube Search",
                                      action: .open("https://www.youtube.com/results?search_query=cats+and+dogs")))
        #expect(CommandRows.site(" ", on: youtube, suggestions: []).isEmpty)
    }

    @Test func withNoSuggestionsTheTypedTextLeads() {
        let site = CommandRows.build(text: "example.com/a", suggestions: [], tabs: [])
        #expect(site.map(\.action) == [.open("https://example.com/a")])
        #expect(site[0].kind == .url)
        let search = CommandRows.build(text: "two words", suggestions: [], tabs: [])
        #expect(search[0].kind == .search)
        #expect(search[0].action == .open("https://www.google.com/search?q=two%20words"))
    }

    @Test func openTabsMatchEveryWordAndComeRightAfterTheDefault() {
        let tabs = [
            TabGroup(space: "general", name: "General", tabs: [Tab(id: "a", url: "https://late.test/", title: "Late Night"),
                                                               Tab(id: "b", url: "https://other.test/", title: "Night")]),
            TabGroup(space: "campus", name: "Campus", tabs: [Tab(id: "c", url: "https://example.edu/night", title: "")]),
        ]
        let rows = CommandRows.build(text: "late", suggestions: late, tabs: tabs)
        #expect(rows[1].action == .tab(space: "general", id: "a"))
        #expect(rows[1].detail == "Switch to tab in General")
        let night = CommandRows.build(text: "NIGHT", suggestions: [], tabs: tabs)
        #expect(night.dropFirst().map(\.action) == [.tab(space: "general", id: "a"), .tab(space: "general", id: "b"),
                                                     .tab(space: "campus", id: "c")])
        #expect(night[3].title == "example.edu")
        #expect(CommandRows.build(text: "late night", suggestions: [], tabs: tabs).dropFirst().map(\.action)
                == [.tab(space: "general", id: "a")])
    }

    @Test func aRenamedTabShowsItsNameAndMatchesOnIt() {
        var tab = Tab(id: "a", url: "https://docs.test/", title: "Quarterly Report")
        tab.name = "Taxes"
        let tabs = [TabGroup(space: "general", name: "General", tabs: [tab])]
        let rows = CommandRows.build(text: "taxes", suggestions: [], tabs: tabs)
        #expect(rows.dropFirst().map(\.action) == [.tab(space: "general", id: "a")])
        #expect(rows.dropFirst().map(\.title) == ["Taxes"])
        #expect(CommandRows.build(text: "quarterly", suggestions: [], tabs: tabs).dropFirst().map(\.action)
                == [.tab(space: "general", id: "a")])
    }

    private let commands = [
        Command(id: "1.3", title: "Close Tab", detail: "File, ⌘W"),
        Command(id: "2.5", title: "Copy URL", detail: "Edit, ⇧⌘C"),
        Command(id: "2.6", title: "Copy URL as Markdown", detail: "Edit, ⌥⇧⌘C"),
        Command(id: "3.9.2", title: "Inspect Elements", detail: "Developer, ⌥⌘C"),
        Command(id: "4.2", title: "Pin Tab", detail: "Tabs, ⌘D"),
        Command(id: "4.4", title: "Clear Open Tabs", detail: "Tabs, ⇧⌘K"),
    ]

    @Test func aCommandMatchesWhenEveryWordStartsAWordOfItsTitle() {
        let titles = { (text: String) in
            CommandRows.build(text: text, suggestions: [], tabs: [], commands: self.commands).filter { $0.kind == .command }.map(\.title)
        }
        #expect(titles("ur co") == ["Copy URL", "Copy URL as Markdown"])
        #expect(titles("PIN") == ["Pin Tab"])
        #expect(titles("rl") == [])
        #expect(titles("spect") == [])
    }

    @Test func threeCommandsComeRightAfterTheTopRowAndBeforeTabs() {
        let tabs = [TabGroup(space: "general", name: "General", tabs: [Tab(id: "a", url: "https://c.test/", title: "Copy desk")])]
        let rows = CommandRows.build(text: "c", suggestions: [], tabs: tabs, commands: commands)
        #expect(rows.first?.kind == .search)
        #expect(rows.dropFirst().map(\.action) == [.command("1.3"), .command("2.5"), .command("2.6"),
                                                    .tab(space: "general", id: "a")])
        #expect(rows[1].kind == .command)
        #expect(rows[1].title == "Close Tab")
        #expect(rows[1].detail == "File, ⌘W")
    }

    @Test func onlyPagesHushCanForgetMakeRowsTheUserCanRemove() {
        let third = match("history-title", "http://127.0.0.1:5000/third", text: "127.0.0.1:5000/third", detail: "Third",
                          relevance: 900, deletable: true)
        let rows = CommandRows.build(text: "thir", suggestions: [third], tabs: [])
        #expect(rows.map(\.deletable) == [false, true])
        let closed = Command(id: "5.1.0", title: "Third", detail: "Recently Closed", deletable: true)
        let command = Command(id: "3.1", title: "Thirty Days", detail: "View")
        let withCommands = CommandRows.build(text: "thir", suggestions: [third], tabs: [], commands: [closed, command])
        #expect(withCommands.map(\.title) == ["thir", "Third", "Thirty Days", "Third"])
        #expect(withCommands.map(\.deletable) == [false, true, false, true])
        let site = CommandRows.site("thir", on: youtube, suggestions: [third])
        #expect(site.map(\.deletable) == [false, true])
    }

    private func script(_ id: String, _ title: String, day: Int) -> ScriptEntry {
        ScriptEntry(id: id, title: title, space: "general", created: Date(timeIntervalSince1970: TimeInterval(day * 86_400)))
    }

    @Test func savedScriptsMatchEveryWordOfTheirTitleNewestFirstAndShowOnceATitle() {
        let scripts = [
            script("s1", "todo http://x.test/todo", day: 3), script("s2", "Send the weekly report", day: 1),
            script("s3", "todo http://x.test/todo", day: 4), script("s4", "File the todo list", day: 2),
            script("s5", "check todo inbox", day: 5), script("s6", "todo again", day: 0),
        ]
        let rows = CommandRows.build(text: "TODO", suggestions: [], tabs: [], scripts: scripts).filter { $0.kind == .script }
        #expect(rows.map(\.action) == [.script("s5"), .script("s3"), .script("s4")])
        #expect(rows[1] == CommandRow(kind: .script, title: "todo http://x.test/todo", detail: "Script", action: .script("s3"),
                                      deletable: true))
        #expect(CommandRows.build(text: "week rep", suggestions: [], tabs: [], scripts: scripts).filter { $0.kind == .script }
            .map(\.action) == [.script("s2")])
        #expect(CommandRows.build(text: "todo report", suggestions: [], tabs: [], scripts: scripts).allSatisfy { $0.kind != .script })
    }

    @Test func scriptRowsComeAfterCommandsAndBeforeTabs() {
        let tabs = [TabGroup(space: "general", name: "General", tabs: [Tab(id: "a", url: "https://c.test/", title: "Copy desk")])]
        let rows = CommandRows.build(text: "copy", suggestions: [], tabs: tabs, commands: commands,
                                     scripts: [script("s1", "Copy the invoice", day: 1)])
        #expect(rows.dropFirst().map(\.action) == [.command("2.5"), .command("2.6"), .script("s1"), .tab(space: "general", id: "a")])
    }

    @Test func rowsStopAtTheLimitAndEmptyTextHasNone() {
        let many = (0..<12).map { match("search-suggest", "https://s.test/\($0)", text: "s\($0)", relevance: 500 - $0) }
        #expect(CommandRows.build(text: "s", suggestions: many, tabs: []).count == CommandRows.limit)
        #expect(CommandRows.build(text: "  ", suggestions: many, tabs: []).isEmpty)
    }

    @Test func theAskRowComesLastAfterAFullListWithTheTypedJob() {
        let many = (0..<12).map { match("search-suggest", "https://s.test/\($0)", text: "s\($0)", relevance: 500 - $0) }
        let rows = CommandRows.build(text: " list my spaces ", suggestions: many, tabs: [], ask: true)
        #expect(rows.count == CommandRows.limit + 1)
        #expect(rows.last == CommandRow(kind: .ask, title: "list my spaces", detail: "Ask Claude", action: .ask("list my spaces")))
        #expect(rows.allSatisfy { $0.key == nil })
        #expect(!CommandRows.build(text: "s", suggestions: many, tabs: []).contains { $0.kind == .ask })
        #expect(CommandRows.build(text: "  ", suggestions: many, tabs: [], ask: true).isEmpty)
    }

    @Test func theTabKeyShowsOnTheRowTabActsOn() {
        let rows = CommandRows.build(text: "late", suggestions: late, tabs: [], site: youtube, ask: true)
        #expect(rows.compactMap(\.key) == ["⇥"])
        #expect(rows.first { $0.key != nil }?.kind == .site)
        #expect(rows.last?.kind == .ask)
    }

    @Test func theAskRowNeverShowsTheTabKey() {
        let rows = CommandRows.build(text: "late", suggestions: late, tabs: [], ask: true)
        #expect(rows.last?.kind == .ask)
        #expect(rows.allSatisfy { $0.key == nil })
    }
}

@Suite struct CommandBarModelTests {
    private func rows(_ urls: String...) -> [CommandRow] {
        urls.map { CommandRow(kind: .url, title: $0, detail: $0, action: .open($0)) }
    }

    private func filled(_ site: String, _ inline: String, deletable: Bool = false) -> CommandRow {
        CommandRow(kind: .history, title: site, detail: site, action: .open("https://\(site)/"), inline: inline, deletable: deletable)
    }

    @Test func acceptTakesTheFillAsTypedText() {
        var model = CommandBarModel()
        model.edit("exa", deleting: false)
        _ = model.show([filled("example.com", "mple.com")] + rows("https://b.test/"), for: "exa")
        #expect(model.fill == "mple.com")
        let whole = model.accept()
        #expect(whole == "example.com")
        #expect(model.typed == "example.com")
        #expect(model.fill.isEmpty)
        #expect(!model.preventInline)
        let again = model.accept()
        #expect(again == nil)
    }

    @Test func acceptLeavesTheFillAloneOnceTheSelectionMoved() {
        var model = CommandBarModel()
        model.edit("exa", deleting: false)
        _ = model.show([filled("example.com", "mple.com")] + rows("https://b.test/"), for: "exa")
        model.move(by: 1)
        let whole = model.accept()
        #expect(whole == nil)
        #expect(model.typed == "exa")
        #expect(model.fill == "mple.com")
    }

    @Test func acceptHasNothingToTakeWithoutAFill() {
        var model = CommandBarModel()
        model.edit("exa", deleting: false)
        _ = model.show(rows("https://a.test/", "https://b.test/"), for: "exa")
        let whole = model.accept()
        #expect(whole == nil)
        #expect(model.typed == "exa")
    }

    private func history(_ urls: String...) -> [CommandRow] {
        urls.map { CommandRow(kind: .history, title: $0, detail: $0, action: .open($0), deletable: true) }
    }

    @Test func anAnswerForOlderTextIsDropped() {
        var bar = CommandBarModel()
        bar.edit("githu", deleting: false)
        let shown1 = bar.show(rows("a"), for: "gith")
        #expect(!shown1)
        #expect(bar.rows.isEmpty)
        let shown2 = bar.show(rows("b"), for: "githu")
        #expect(shown2)
        #expect(bar.rows == rows("b"))
    }

    @Test func returnOnRowsForOlderTextTakesNoRow() {
        var bar = CommandBarModel()
        bar.edit("gith", deleting: false)
        _ = bar.show(rows("a", "b"), for: "gith")
        #expect(bar.choice() == rows("a")[0])
        bar.edit("githu", deleting: false)
        #expect(bar.choice() == nil)
    }

    @Test func aPickedRowStaysPickedWhenNewerRowsArrive() {
        var bar = CommandBarModel()
        bar.edit("x", deleting: false)
        _ = bar.show(rows("a", "b"), for: "x")
        bar.move(by: 1)
        _ = bar.show(rows("c", "a", "b"), for: "x")
        #expect(bar.selected == 2)
        _ = bar.show(rows("d"), for: "x")
        #expect(bar.selected == 0)
        bar.move(by: -1)
        #expect(bar.selected == 0)
    }

    @Test func theFillFollowsTypingAndReturnOpensIt() {
        var bar = CommandBarModel()
        let github = filled("github.com", "hub.com")
        bar.edit("git", deleting: false)
        let shown3 = bar.show([github] + rows("x"), for: "git")
        #expect(shown3)
        #expect(bar.fill == "hub.com")
        bar.edit("giTh", deleting: false)
        #expect(bar.fill == "ub.com")
        // The instant row for the new text has no inline text, so the filled row stays on top.
        _ = bar.show(rows("giTh", "x"), for: "giTh")
        #expect(bar.fill == "ub.com")
        #expect(bar.rows.map(\.action) == [github.action, .open("giTh"), .open("x")])
        #expect(bar.choice() == github)
        bar.edit("githx", deleting: false)
        #expect(bar.fill == "")
        #expect(bar.choice() == nil)
    }

    @Test func aDeleteDropsTheFillUntilTheNextLetter() {
        var bar = CommandBarModel()
        let github = filled("github.com", "hub.com")
        bar.edit("git", deleting: false)
        _ = bar.show([github], for: "git")
        bar.edit("git", deleting: true)
        #expect(bar.fill == "")
        #expect(bar.preventInline)
        // An answer still on its way was asked for with filling on, so it is dropped.
        let shown4 = bar.show([github], for: "git")
        #expect(!shown4)
        let shown5 = bar.show(rows("git"), for: "git")
        #expect(shown5)
        #expect(bar.choice() == rows("git")[0])
        bar.edit("gith", deleting: false)
        #expect(!bar.preventInline)
        _ = bar.show([filled("github.com", "ub.com")], for: "gith")
        #expect(bar.fill == "ub.com")
    }

    @Test func aRemovedRowGoesAndTheSelectionLandsOnTheNextRow() {
        var bar = CommandBarModel()
        bar.edit("x", deleting: false)
        _ = bar.show(rows("x") + history("b", "c"), for: "x")
        #expect(bar.remove() == nil)
        #expect(bar.rows.count == 3)
        bar.move(by: 1)
        #expect(bar.remove() == history("b")[0])
        #expect(bar.rows == rows("x") + history("c"))
        #expect(bar.selected == 1)
        #expect(bar.remove() == history("c")[0])
        #expect(bar.rows == rows("x"))
        #expect(bar.selected == 0)
        #expect(bar.remove() == nil)
    }

    @Test func aLateAnswerForTheSameTextLeavesARemovedRowOut() {
        var bar = CommandBarModel()
        bar.edit("x", deleting: false)
        _ = bar.show(rows("x") + history("b", "c"), for: "x")
        bar.move(by: 1)
        _ = bar.remove()
        _ = bar.show(rows("x") + history("b", "c"), for: "x")
        #expect(bar.rows == rows("x") + history("c"))
        bar.edit("xy", deleting: false)
        _ = bar.show(rows("xy") + history("b"), for: "xy")
        #expect(bar.rows == rows("xy") + history("b"))
    }

    @Test func removingTheFilledRowDropsTheFill() {
        var bar = CommandBarModel()
        let github = filled("github.com", "hub.com", deletable: true)
        bar.edit("git", deleting: false)
        _ = bar.show([github] + rows("x"), for: "git")
        #expect(bar.fill == "hub.com")
        #expect(bar.remove() == github)
        #expect(bar.fill == "")
        #expect(bar.choice() == rows("x")[0])
        _ = bar.show([github] + rows("x"), for: "git")
        #expect(bar.fill == "")
        #expect(bar.rows == rows("x"))
    }

    private func withTiles(_ count: Int, rows list: [CommandRow]) -> CommandBarModel {
        var bar = CommandBarModel()
        _ = bar.show(list, for: "", tiles: count)
        return bar
    }

    @Test func upFromTheTopRowLandsOnTheFirstTileAndDownGoesBack() {
        var bar = withTiles(3, rows: rows("a", "b"))
        #expect(bar.tile == nil)
        #expect(bar.selected == 0)
        bar.moveUp()
        #expect(bar.tile == 0)
        bar.moveUp()
        #expect(bar.tile == 0)
        bar.moveDown()
        #expect(bar.tile == nil)
        #expect(bar.selected == 0)
    }

    @Test func upFromALowerRowStepsUpTheRowsFirst() {
        var bar = withTiles(3, rows: rows("a", "b"))
        bar.moveDown()
        #expect(bar.selected == 1)
        bar.moveUp()
        #expect(bar.selected == 0)
        #expect(bar.tile == nil)
    }

    @Test func leftAndRightStopAtTheEndsOfTheTiles() {
        var bar = withTiles(3, rows: rows("a"))
        let onRows = bar.moveAlong(by: 1)
        #expect(!onRows)
        #expect(bar.tile == nil)
        bar.moveUp()
        _ = bar.moveAlong(by: -1)
        #expect(bar.tile == 0)
        for _ in 0..<4 {
            let moved = bar.moveAlong(by: 1)
            #expect(moved)
        }
        #expect(bar.tile == 2)
    }

    @Test func tilesTakeUpWhenThereAreNoRows() {
        var bar = withTiles(2, rows: [])
        bar.moveUp()
        #expect(bar.tile == 0)
        bar.moveDown()
        #expect(bar.tile == nil)
        #expect(bar.selected == 0)
    }

    @Test func typingHidesTheTilesAndPutsTheSelectionOnTheRows() {
        var bar = withTiles(3, rows: rows("a", "b"))
        bar.moveUp()
        bar.edit("x", deleting: false)
        #expect(bar.tile == nil)
        #expect(bar.tiles == 0)
        bar.moveUp()
        #expect(bar.tile == nil)
        bar.edit("  ", deleting: true)
        #expect(bar.tiles == 3)
        bar.edit("", deleting: true)
        #expect(bar.tiles == 3)
    }

    @Test func withNoTilesUpWrapsToTheLastRowAsBefore() {
        var bar = withTiles(0, rows: rows("a", "b"))
        bar.moveUp()
        #expect(bar.tile == nil)
        #expect(bar.selected == 1)
        let along = bar.moveAlong(by: 1)
        #expect(!along)
    }

    @Test func aNewAnswerKeepsTheTileOrDropsItWhenTilesShrink() {
        var bar = withTiles(3, rows: rows("a"))
        bar.moveUp()
        _ = bar.moveAlong(by: 1)
        _ = bar.show(rows("b"), for: "", tiles: 3)
        #expect(bar.tile == 1)
        _ = bar.show(rows("b"), for: "", tiles: 0)
        #expect(bar.tile == nil)
    }

    @Test func tabStepsThroughRowsAndLeavesTheTiles() {
        var bar = withTiles(3, rows: rows("a", "b"))
        bar.moveUp()
        bar.move(by: 1)
        #expect(bar.tile == nil)
        #expect(bar.selected == 0)
    }

    @Test func aRemovedPagesOtherRowsHideUntilTheTextChangesAndTheTypedRowStays() {
        var bar = CommandBarModel()
        let closed = CommandRow(kind: .command, title: "b", detail: "Recently Closed", action: .command("5.1.0"), deletable: true)
        bar.edit("x", deleting: false)
        _ = bar.show(rows("x") + [closed] + history("b", "c"), for: "x")
        bar.move(by: 3)
        bar.hide([.command("5.1.0"), .open("b"), .open("x")])
        #expect(bar.rows == rows("x") + history("c"))
        #expect(bar.choice() == history("c")[0])
        _ = bar.show(rows("x") + [closed] + history("b", "c"), for: "x")
        #expect(bar.rows == rows("x") + history("c"))
        bar.edit("xy", deleting: false)
        _ = bar.show(rows("xy") + [closed] + history("b"), for: "xy")
        #expect(bar.rows == rows("xy") + [closed] + history("b"))

        var filling = CommandBarModel()
        let github = filled("github.com", "hub.com", deletable: true)
        filling.edit("git", deleting: false)
        _ = filling.show([github] + rows("x"), for: "git")
        filling.hide([github.action])
        #expect(filling.fill == "")
        #expect(filling.rows == rows("x"))
        #expect(filling.selected == 0)
    }
}

@Suite struct CommandKeywordTests {
    @Test func aKeywordMatchesLikeATitleWord() {
        let list = [Command(id: "0.1", title: "What's New in Hush", detail: "Hush", keywords: ["changelog", "release", "notes"]),
                    Command(id: "1.1", title: "Pin Tab", detail: "Tabs")]
        let ids = { (text: String) in
            CommandRows.build(text: text, suggestions: [], tabs: [], commands: list).filter { $0.kind == .command }.map(\.title)
        }
        #expect(ids("change") == ["What's New in Hush"])
        #expect(ids("release no") == ["What's New in Hush"])
        #expect(ids("new changelog") == ["What's New in Hush"])
        #expect(ids("log") == [])
        #expect(ids("pin") == ["Pin Tab"])
    }
}
