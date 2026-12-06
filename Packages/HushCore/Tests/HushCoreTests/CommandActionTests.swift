import Testing
import HushCore

@Suite struct CommandActionTests {
    private func list(_ row: CommandRow, split: String? = "no split", copy: Bool = false) -> [String] {
        CommandAction.list(for: row, splitBlock: split, canCopy: copy).map { action in
            "\(action.title) \(action.shortcut)" + (action.blocked.map { " (\($0))" } ?? "")
        }
    }

    @Test func aRemovableHistoryRowCanTakeEveryAction() {
        let row = CommandRow(kind: .history, title: "Third", detail: "", action: .open("http://x/third"), deletable: true)
        #expect(list(row, split: nil, copy: true) == ["Open ↩", jump, "Open in Split View ⌘↩", "Copy Link ⇧⌘C", "Remove from History ⌃X"])
    }

    private let jump = "Switch to Tab in Its Space ⌥↩ (Only a tab open in another Space switches there)"

    @Test func everyRowListsTheSameActionsAndSaysWhyItCantTakeOne() {
        #expect(list(CommandRow(kind: .search, title: "q", detail: "", action: .open("http://g/?q=q")), split: nil) == [
            "Search ↩", jump, "Open in Split View ⌘↩", "Copy Link ⇧⌘C (This row has no link to copy)",
            "Remove from History ⌃X (Only history rows can be removed)",
        ])
        #expect(list(CommandRow(kind: .tab, title: "Hello", detail: "", action: .tab(space: "general", id: "t1")),
                     split: "Favorites stay out of Split View", copy: true) == [
            "Switch to Tab ↩", jump, "Add to Split View ⌘↩ (Favorites stay out of Split View)", "Copy Link ⇧⌘C",
            "Remove from History ⌃X (Open tabs leave the list when you close them)",
        ])
        #expect(list(CommandRow(kind: .command, title: "Third", detail: "Recently Closed", action: .command("c1"), deletable: true),
                     copy: true) == ["Reopen Tab ↩", jump, "Open in Split View ⌘↩ (no split)", "Copy Link ⇧⌘C", "Remove from History ⌃X"])
        #expect(list(CommandRow(kind: .ask, title: "what is this", detail: "Ask Claude", action: .ask("what is this"))) == [
            "Ask Claude ↩", jump, "Open in Split View ⌘↩ (no split)", "Copy Link ⇧⌘C (This row has no link to copy)",
            "Remove from History ⌃X (Only history rows can be removed)",
        ])
    }

    @Test func aScriptRowRunsAndRemovesItsScriptAndHasNoPageOrLink() {
        let row = CommandRow(kind: .script, title: "todo", detail: "Script", action: .script("s1"), deletable: true)
        #expect(list(row, split: "Only pages and tabs open in Split View") == [
            "Run Script ↩", jump, "Open in Split View ⌘↩ (Only pages and tabs open in Split View)",
            "Copy Link ⇧⌘C (This row has no link to copy)", "Remove Script ⌃X",
        ])
    }

    @Test func eachRowNamesItsMainAction() {
        let main = { (row: CommandRow) in CommandAction.list(for: row, splitBlock: nil, canCopy: false)[0].title }
        #expect(main(CommandRow(kind: .command, title: "Pin Tab", detail: "Tabs", action: .command("m1"))) == "Run Command")
        #expect(main(CommandRow(kind: .site, title: "Search YouTube", detail: "Tab", action: .site("yt"))) == "Search YouTube")
        #expect(main(CommandRow(kind: .url, title: "x.com", detail: "", action: .open("https://x.com"))) == "Open")
    }

    @Test func aBarWithItsOwnJobNamesTheMainActionItself() {
        let row = CommandRow(kind: .tab, title: "Docs", detail: "Add to chat", action: .tab(space: "general", id: "t1"))
        let list = CommandAction.list(for: row, splitBlock: "This bar adds a tab to the chat", canCopy: true, choose: "Add to Chat")
        #expect(list.map(\.title) == ["Add to Chat", "Switch to Tab in Its Space", "Add to Split View", "Copy Link", "Remove from History"])
        #expect(list[2].blocked == "This bar adds a tab to the chat")
    }

    @Test func anotherSpacesTabOpensHereOnReturnAndSwitchesThereOnOptionReturn() {
        let row = CommandRow(kind: .tab, title: "Cloudflare", detail: "Open here, also in Store", action: .tab(space: "store", id: "t1"),
                             elsewhere: "Store")
        #expect(list(row, split: "Split View takes tabs from this Space only", copy: true) == [
            "Open Here ↩", "Switch to Tab in Store ⌥↩", "Add to Split View ⌘↩ (Split View takes tabs from this Space only)",
            "Copy Link ⇧⌘C", "Remove from History ⌃X (Open tabs leave the list when you close them)",
        ])
        let chat = CommandAction.list(for: row, splitBlock: nil, canCopy: true, choose: "Add to Chat")
        #expect(chat[1].blocked == "This bar adds a tab to the chat")
    }
}
