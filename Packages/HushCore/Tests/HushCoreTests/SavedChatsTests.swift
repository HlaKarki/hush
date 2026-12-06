import Foundation
import Testing
import HushCore

private func done(_ job: String, answer: String = "Hi") -> ClaudeRun {
    var run = ClaudeRun(job: job)
    run.apply(.started(session: "session-\(job)", model: "claude-opus-5-5"))
    run.apply(.tool("Reading the page"))
    run.apply(.finished(answer: answer, failed: false, cost: 0.01, seconds: 2.4))
    return run
}

private func chat(_ number: Int, _ run: ClaudeRun, used: Double = 0, tab: String? = nil) -> SavedChats.Chat {
    SavedChats.Chat(number: number, space: "general", spaceName: "General",
                    origin: tab.map { SavedChats.Origin(tab: $0, space: "general", title: "Hello", site: "example.com") },
                    created: Date(timeIntervalSinceReferenceDate: 1000.25 + Double(number)),
                    used: Date(timeIntervalSinceReferenceDate: used), run: run)
}

@Suite struct SavedChatsTests {
    @Test func aFileReadsBackAsItWasWritten() throws {
        var first = chat(1, done("say hi"), used: 10, tab: "tab-a")
        first.pick = "sonnet"
        first.unread = true
        first.script = "script-1"
        first.actedInTab = true
        first.steps = [["tool": "execute", "args": ["task": "todo"], "frame": 0]]
        first.frames = [RecordedFrame(label: "Working in todo", url: "http://127.0.0.1/todo", title: "To-do", shot: "0.jpg",
                                      broke: "Step 2 of 3: no ref e7", recorded: "0-recorded.jpg")]
        var asked = done("say more")
        let asks = asked.followUp("and then?")
        #expect(asks)
        asked.apply(.started(session: "session-say more", model: "claude-opus-5-5"))
        asked.apply(.finished(answer: "Then this", failed: false, cost: 0.02, seconds: 61))
        let file = SavedChats(last: 4, chats: [first, chat(4, asked, used: 20)], tabs: ["tab-a": 1, "": 4], repeats: ["script-1": 1],
                              panels: ["tab-a": "what about", "tab-b": ""])
        let back = try SavedChats.decoded(try file.encoded())
        #expect(back.last == 4)
        #expect(back.tabs == ["tab-a": 1, "": 4])
        #expect(back.repeats == ["script-1": 1])
        #expect(back.panels == file.panels)
        #expect(back.chats.map(\.number) == [1, 4])
        let one = back.chats[0]
        #expect(one.origin == SavedChats.Origin(tab: "tab-a", space: "general", title: "Hello", site: "example.com"))
        #expect(one.created == first.created)
        #expect(one.used == first.used)
        #expect(one.pick == "sonnet")
        #expect(one.unread)
        #expect(one.script == "script-1")
        #expect(one.actedInTab)
        #expect(one.steps == first.steps)
        #expect(one.frames == first.frames)
        #expect(one.run.state == .done)
        #expect(one.run.answer == "Hi")
        #expect(one.run.session == "session-say hi")
        #expect(one.run.steps == ["Reading the page"])
        #expect(one.run.transcript.last?.actionsLabel?.hasPrefix("Opus 5.5, ") == true)
        // A turn's clock rides in the file, so a relaunch reads the same row.
        #expect(one.run.transcript.last?.started == first.run.transcript.last?.started)
        #expect(one.run.transcript.last?.ended == first.run.transcript.last?.ended)
        #expect(one.run.sources == first.run.sources)
        let two = back.chats[1].run
        #expect(two.transcript.map(\.question) == ["say more", "and then?"])
        #expect(two.transcript.map(\.answer) == ["Hi", "Then this"])
        #expect(two.cost == 0.03)
        #expect(back.chats[1].origin == nil)
        #expect(try back.encoded() == file.encoded())
    }

    @Test func aChatMovedToAnotherTabAndSpaceReadsBackThere() throws {
        var moved = chat(1, done("say hi"), used: 10, tab: "tab-a")
        moved.origin = SavedChats.Origin(tab: "tab-z", space: "campus", title: "Canvas", site: "canvas.example.edu")
        moved.space = "campus"
        moved.spaceName = "Campus"
        let file = SavedChats(last: 1, chats: [moved], tabs: ["tab-z": 1])
        let back = try SavedChats.decoded(try file.encoded())
        #expect(back.chats[0].origin == moved.origin)
        #expect(back.chats[0].space == "campus")
        #expect(back.chats[0].spaceName == "Campus")
        #expect(back.restored().kept.tabs == ["tab-z": 1])
    }

    @Test func aChatsAddedTabsAndAnUnsentQuestionsTabsReadBack() throws {
        var first = chat(1, done("compare these"), used: 10, tab: "tab-a")
        first.tabs = [ChatTab(tab: "tab-b", title: "Pricing", site: "example.com"), ChatTab(tab: "tab-c", title: "Docs", site: nil)]
        let file = SavedChats(last: 1, chats: [first, chat(2, done("say hi"), used: 5)], tabs: ["tab-a": 1], panels: ["tab-d": "and these?"],
                              panelTabs: ["tab-d": [ChatTab(tab: "tab-e", title: "Plans", site: "plans.example")]])
        let back = try SavedChats.decoded(try file.encoded())
        #expect(back.chats[0].tabs == first.tabs)
        #expect(back.chats[1].tabs == nil)
        #expect(back.panelTabs == ["tab-d": [ChatTab(tab: "tab-e", title: "Plans", site: "plans.example")]])
        #expect(back.restored().kept.chats[0].tabs == first.tabs)
        #expect(back.restored().kept.panelTabs == back.panelTabs)
    }

    @Test func aFileFromBeforeAddedTabsReadsWithNoneAndWritesTheSameBytes() throws {
        let file = SavedChats(last: 1, chats: [chat(1, done("say hi"), used: 10, tab: "tab-a")], tabs: ["tab-a": 1], panels: ["tab-a": "next"])
        let bytes = try file.encoded()
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(!text.contains("panelTabs"))
        #expect(!text.contains("\"tabs\":["))
        #expect(!text.contains("imported"))
        let back = try SavedChats.decoded(bytes)
        #expect(back.panelTabs == nil)
        #expect(back.chats[0].tabs == nil)
        #expect(back.chats[0].imported == nil)
        #expect(try back.encoded() == bytes)
    }

    @Test func anImportedChatStaysImportedThroughALaunch() throws {
        var first = chat(1, done("say hi"), used: 10)
        first.imported = true
        let back = try SavedChats.decoded(try SavedChats(last: 1, chats: [first]).encoded())
        #expect(back.chats[0].imported == true)
        #expect(back.restored().kept.chats[0].imported == true)
    }

    @Test func aRunningChatComesBackStoppedWithItsSessionAndQuestion() throws {
        var run = done("say hi")
        let asks = run.followUp("and then?")
        #expect(asks)
        run.apply(.started(session: "session-say hi", model: "claude-opus-5-5"))
        run.apply(.tool("Reading the page"))
        let file = SavedChats(last: 1, chats: [chat(1, run)])
        let back = try SavedChats.decoded(try file.encoded()).restored().kept.chats[0].run
        #expect(back.state == .stopped)
        #expect(back.question == "and then?")
        #expect(back.session == "session-say hi")
        #expect(back.steps == ["Reading the page"])
        #expect(back.detail == "Stopped")
        #expect(back.transcript.map(\.state) == [.done, .stopped])
        // A relaunch hours later keeps no end time, so the stopped turn reads no clock.
        #expect(back.transcript.last?.ended == nil)
        #expect(back.transcript.last?.actionsLabel == "Opus 5.5")
        var again = back
        let retries = again.retry()
        #expect(retries)
        #expect(again.transcript.map(\.question) == ["say hi", "and then?", "and then?"])
    }

    @Test func aHalfWrittenAnswerStaysOutOfTheFile() throws {
        var run = ClaudeRun(job: "say hi")
        run.apply(.started(session: "s", model: nil))
        run.apply(.newMessage)
        run.apply(.writing("A half-written thought"))
        run.apply(.said("A half-written thought"))
        let data = try SavedChats(last: 1, chats: [chat(1, run)]).encoded()
        #expect(!String(decoding: data, as: UTF8.self).contains("half-written"))
        let back = try SavedChats.decoded(data).chats[0].run
        #expect(back.draft == nil)
        #expect(back.live == nil)
        #expect(back.state == .running)
    }

    @Test func aChatsEffortReadsBackAndAnOlderFileWritesAsItWas() throws {
        var first = chat(1, done("say hi"), used: 10, tab: "tab-a")
        first.effort = "high"
        let back = try SavedChats.decoded(try SavedChats(last: 1, chats: [first]).encoded())
        #expect(back.chats[0].effort == "high")
        #expect(try back.encoded() == SavedChats(last: 1, chats: [first]).encoded())
        let older = SavedChats(last: 1, chats: [chat(2, done("say more"), used: 5)], tabs: ["tab-b": 2])
        let bytes = try older.encoded()
        #expect(!String(decoding: bytes, as: UTF8.self).contains("effort"))
        #expect(try SavedChats.decoded(bytes).chats[0].effort == nil)
        #expect(try SavedChats.decoded(bytes).encoded() == bytes)
    }

    @Test func theAccountsPickReadsBackThroughALaunchAndAFileFromBeforeItHasNone() throws {
        let older = try SavedChats(last: 1, chats: [chat(1, done("say hi"), used: 10, tab: "tab-a")], tabs: ["tab-a": 1]).encoded()
        let text = String(decoding: older, as: UTF8.self)
        #expect(!text.contains("\"pick\""))
        #expect(!text.contains("\"effort\""))
        let none = try SavedChats.decoded(older)
        #expect(none.pick == nil)
        #expect(none.effort == nil)
        #expect(try none.encoded() == older)
        let file = SavedChats(last: 1, chats: [chat(1, done("say hi"), used: 10, tab: "tab-a")], tabs: ["tab-a": 1], pick: "opus", effort: "high")
        let back = try SavedChats.decoded(try file.encoded())
        #expect(back.pick == "opus")
        #expect(back.effort == "high")
        #expect(back.chats[0].pick == nil)
        #expect(back.restored().kept.pick == "opus")
        #expect(back.restored().kept.effort == "high")
        #expect(SavedChats(pick: "opus").restored().kept.pick == "opus")
    }

    @Test func onlyTheNewestChatsStayAndWhatNamedTheRestGoes() {
        let file = SavedChats(last: 9, chats: [chat(1, done("a"), used: 30), chat(2, done("b"), used: 10), chat(5, done("c"), used: 20),
                                               chat(9, done("d"), used: 40)],
                              tabs: ["tab-a": 1, "tab-b": 2, "": 5, "tab-x": 77], repeats: ["script-1": 2, "script-2": 9],
                              panels: ["tab-b": ""])
        let (kept, dropped) = file.restored(limit: 2)
        #expect(kept.chats.map(\.number) == [1, 9])
        #expect(dropped == [2, 5])
        #expect(kept.tabs == ["tab-a": 1])
        #expect(kept.repeats == ["script-2": 9])
        // A panel belongs to its tab, so it stays without its chat.
        #expect(kept.panels == file.panels)
        #expect(kept.last == 9)
        #expect(file.restored().kept.chats.count == 4)
        #expect(file.restored().dropped == [])
    }

    @Test func aPinnedChatStaysPastTheLimitAndDoesNotCountTowardIt() {
        var chats = (1...60).map { chat($0, done("chat \($0)"), used: Double($0), tab: "tab-\($0)") }
        chats[0].pinned = true
        chats[1].pinned = true
        let file = SavedChats(last: 60, chats: chats, tabs: Dictionary(uniqueKeysWithValues: (1...60).map { ("tab-\($0)", $0) }))
        let (kept, dropped) = file.restored(limit: 10)
        // The two oldest chats are pinned, so they stay beside the newest 10 unpinned ones.
        #expect(kept.chats.map(\.number) == [1, 2] + Array(51...60))
        #expect(kept.chats.filter { $0.pinned == true }.map(\.number) == [1, 2])
        #expect(dropped.count == 48)
        #expect(kept.tabs.keys.contains("tab-1") && kept.tabs.keys.contains("tab-2") && kept.tabs.keys.contains("tab-60"))
        #expect(!kept.tabs.keys.contains("tab-50"))
    }

    @Test func aNewChatNeverTakesANumberTheFileEverUsed() {
        let low = SavedChats(last: 1, chats: [chat(3, done("a")), chat(7, done("b"), used: 5)])
        #expect(low.restored().kept.last == 7)
        // A dropped chat's folder can still hold its recording, so its number stays used.
        #expect(low.restored(limit: 1).kept.last == 7)
        #expect(low.restored(limit: 1).kept.chats.map(\.number) == [7])
        #expect(SavedChats(last: 12, chats: []).restored().kept.last == 12)
    }

    @Test func twoChatsWithOneNumberKeepTheFirst() {
        let file = SavedChats(last: 2, chats: [chat(2, done("first")), chat(2, done("second"), used: 50)], tabs: ["tab-a": 2])
        let (kept, dropped) = file.restored()
        #expect(kept.chats.map(\.run.job) == ["first"])
        #expect(dropped == [])
        #expect(kept.tabs == ["tab-a": 2])
    }

    @Test func aBrokenOrNewerFileDoesNotRead() throws {
        #expect(throws: (any Error).self) { try SavedChats.decoded(Data("{\"chats\": 3".utf8)) }
        #expect(throws: (any Error).self) { try SavedChats.decoded(Data("[]".utf8)) }
        var newer = SavedChats(last: 1, chats: [])
        newer.version = SavedChats.version + 1
        let data = try newer.encoded()
        #expect(throws: SavedChats.Unreadable.newer(SavedChats.version + 1)) { try SavedChats.decoded(data) }
        #expect(try SavedChats.decoded(try SavedChats().encoded()) == SavedChats())
    }
}
