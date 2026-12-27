import AppKit
import HushCore

// Tabs the user lends the agent by name. A lend writes no task.json, so it never outlives Hush and task_list never shows an
// ended one.
@MainActor
final class Lends {
    enum Mode: String { case read, actions }
    enum Reason: String { case user, closed, agent, crashed, run }

    @MainActor
    final class Lend {
        let name: String
        fileprivate(set) var space: String
        let tab: String
        // A read of a tab that never loaded holds no page until Claude first reads it.
        fileprivate(set) var page: HushPage?
        var mode = Mode.read
        // The Ask Claude chat that may act in the tab during its turn, and how far that has gone.
        fileprivate(set) var driver: String?
        // Only a drive the user sees shows the line, so a line from an earlier turn or a read never outlives it.
        fileprivate(set) var drive = TabDrive.reading { didSet { if !drive.glows { doing = nil } } }
        fileprivate(set) var doing: String?
        // The user had the tab and no call heard of it, so the chat's next act says so and runs nothing.
        fileprivate var handedBack = false
        fileprivate var did: String?
        var waiting: Bool { drive == .taken && inbox.awaitsHandBack }
        var waits: String? {
            if case .asking = drive { return "Claude wants your OK" }
            return waiting ? "Claude is waiting for you" : nil
        }
        // Hush told the user once that Claude waits for the tab.
        fileprivate var toldWaiting = false
        // An answer that came after every approve call gave up waits in the inbox until the agent next asks for events.
        let inbox = AgentInbox()
        // Two chats can read one tab, so a page sends its reports to each agent that drove it.
        var clients: Set<Int> = []

        init(name: String, space: String, tab: String, page: HushPage?) {
            self.name = name
            self.space = space
            self.tab = tab
            self.page = page
        }

        // The file still lands in the user's Downloads, and without its event Claude can't tell that its click saved one.
        fileprivate func downloaded(_ download: PageDownload) {
            if download.state == .started {
                guard mode == .actions || (drive != .reading && drive != .taken) else { return }
            }
            guard inbox.track(download) else { return }
            inbox.report(.object(download.event))
            inbox.settleIfIdle()
        }

        // What a lent tab is to the agent asking: actions, drive (its own chat's tab), taken or read.
        func access(for caller: String?) -> String {
            if let driver, caller == driver { return drive == .taken ? "taken" : "drive" }
            return mode.rawValue
        }
    }

    private let root: URL
    private(set) var all: [String: Lend] = [:]
    var onChange: (() -> Void)?
    var onToast: ((String, Toast.Kind) -> Void)?
    // A chat's first act in the user's tab, so its run can skip the script it would save.
    var onDrive: ((_ run: String) -> Void)?
    var onAsk: ((_ lend: Lend, _ summary: String?) -> Void)?
    var onWaiting: ((_ lend: Lend) -> Void)?
    var userSees: (_ page: HushPage) -> Bool = { _ in false }
    // A tab added to a chat can sleep until Claude reads it, so the shell wakes it and says whether its page came up.
    var onNeed: ((_ lend: Lend) async -> Bool)?
    private var needs: [String: Task<Bool, Never>] = [:]

    init(root: URL) {
        self.root = root
    }

    static func isLent(_ name: String) -> Bool { name.hasPrefix("lent-") }

    func lend(for page: HushPage) -> Lend? { all.values.first { $0.page === page } }
    func lend(forTab id: String) -> Lend? { all.values.first { $0.tab == id } }

    @discardableResult
    func lend(_ page: HushPage, tab: String, space: String, quiet: Bool = false) -> String {
        if let lend = lend(forTab: tab) {
            if lend.page == nil { give(lend, page) }
            return lend.name
        }
        let name = make(tab: tab, space: space, page: page)
        log(name, ["event": "lent", "space": JSON(space), "url": JSON(page.url?.absoluteString)])
        if !quiet { onToast?("Lent to Claude as \(name), read-only", .reads) }
        onChange?()
        return name
    }

    // A page costs a renderer, so a chat's read of a tab that never loaded is lent with none and gets one at Claude's first read.
    func lend(tab: String, space: String) -> String {
        if let lend = lend(forTab: tab) { return lend.name }
        let name = make(tab: tab, space: space, page: nil)
        log(name, ["event": "lent", "space": JSON(space), "page": false])
        onChange?()
        return name
    }

    private func make(tab: String, space: String, page: HushPage?) -> String {
        let name = "lent-\((1...).first { all["lent-\($0)"] == nil }!)"
        let lend = Lend(name: name, space: space, tab: tab, page: nil)
        all[name] = lend
        if let page { give(lend, page) }
        return name
    }

    private func give(_ lend: Lend, _ page: HushPage) {
        lend.page = page
        page.lent = true
        page.onDownload = { [weak lend] in lend?.downloaded($0) }
    }

    // The shell made the page a read was waiting for.
    func give(_ name: String, _ page: HushPage) {
        guard let lend = all[name], lend.page == nil else { return }
        give(lend, page)
        log(name, ["event": "page", "url": JSON(page.url?.absoluteString)])
        onChange?()
    }

    // Turning actions off doesn't stop an execute that's running, so it finishes and the next one refuses.
    func setActions(_ name: String, _ on: Bool) {
        guard let lend = all[name], (lend.mode == .actions) != on else { return }
        lend.mode = on ? .actions : .read
        log(name, ["event": "actions", "on": JSON(on)])
        onToast?(on ? "Claude can act on \(name)" : "\(name) is read-only again", on ? .acts : .reads)
        onChange?()
    }

    // Each turn starts over, so a tab the user took over last turn is the chat's to act in again.
    func hand(_ name: String, to run: String) {
        guard let lend = all[name] else { return }
        endTurn(lend, Self.turnOver)
        lend.driver = run
        lend.drive = .reading
        onChange?()
    }

    // The turn is over, so a tab the user lent by hand goes back to how the user lent it.
    func release(_ name: String) {
        guard let lend = all[name], lend.driver != nil else { return }
        endTurn(lend, Self.turnOver)
        lend.driver = nil
        lend.drive = .reading
        onChange?()
    }

    private static let turnOver = ControlFailure("cancelled", "the chat's turn is over, so nothing ran")

    // Nobody is left to hear a held call's answer, so each one fails.
    private func endTurn(_ lend: Lend, _ failure: ControlFailure) {
        let held = lend.inbox.takeHandBackWaiters()
        settle(lend, yes: false)
        withdraw(lend)
        lend.handedBack = false
        lend.did = nil
        held.finish(.failure(failure))
    }

    // Take over and Hand back are one button. An OK has its own two answers, so the button does nothing while one waits.
    func toggle(_ name: String) {
        guard let lend = all[name] else { return }
        let next = lend.drive.isUsers ? lend.drive.handedBack : lend.drive.takenOver
        guard next != lend.drive else { return }
        lend.drive = next
        lend.did = nil
        log(name, ["event": next == .taken ? "taken_over" : "handed_back"])
        if next == .driving { goOn(lend) }
        onChange?()
    }

    // The held calls hear of the hand back now, and with none of them the chat's next act does.
    private func goOn(_ lend: Lend, heard: Bool = false) {
        let held = lend.inbox.takeHandBackWaiters()
        lend.handedBack = held.isEmpty && !heard
        withdraw(lend)
        held.finish(.success(handedBackReply(lend)))
    }

    private func handedBackReply(_ lend: Lend) -> JSON {
        var reply: [String: JSON] = ["handed_back": true, "url": JSON(lend.page?.url?.absoluteString)]
        if let did = lend.did { reply["did"] = JSON(did) }
        return .object(reply)
    }

    private func waitingChanged(_ lend: Lend) {
        if lend.waiting { tellWaiting(lend) } else { withdraw(lend) }
        onChange?()
    }

    // Once per hold, and only for a user who is somewhere else.
    private func tellWaiting(_ lend: Lend) {
        guard lend.waiting, !lend.toldWaiting, let page = lend.page, !userSees(page) else { return }
        lend.toldWaiting = true
        onWaiting?(lend)
    }

    private func withdraw(_ lend: Lend) {
        guard lend.toldWaiting else { return }
        lend.toldWaiting = false
        onAsk?(lend, nil)
    }

    // The user may have left a tab that Claude waits for.
    func userMoved() {
        for lend in all.values { tellWaiting(lend) }
    }

    func answer(_ name: String, yes: Bool) {
        guard let lend = all[name] else { return }
        settle(lend, yes: yes)
        onChange?()
    }

    func lose(_ name: String) {
        guard let lend = all[name], case .asking(let summary) = lend.drive else { return }
        let waiters = lend.inbox.takeWaiters()
        lend.drive = lend.drive.answered
        lend.did = AgentHost.Ask(kind: .approval, text: summary).lost
        if waiters.isEmpty { lend.inbox.report(["type": "approval_lost"]) }
        log(name, ["event": "approval_lost"])
        onAsk?(lend, nil)
        waiters.finish(.failure(AgentHost.lost))
        goOn(lend, heard: !waiters.isEmpty)
        onChange?()
    }

    // A call still waiting gets the answer, and an answer that comes after every call gave up waits in the lend's events.
    private func settle(_ lend: Lend, yes: Bool) {
        guard case .asking(let summary) = lend.drive else { return }
        let waiters = lend.inbox.takeWaiters()
        lend.drive = lend.drive.answered
        lend.did = AgentHost.Ask(kind: .approval, text: summary).did(yes: yes)
        let event = yes ? "approval_done" : "approval_rejected"
        let reply: JSON = ["answer": JSON(yes ? "approved" : "rejected"), "url": JSON(lend.page?.url?.absoluteString)]
        if waiters.isEmpty { lend.inbox.miss("approval", summary, event: event, reply: reply) }
        log(lend.name, ["event": JSON(event)])
        if !yes { lend.page?.clearStage() }
        onAsk?(lend, nil)
        waiters.finish(.success(reply))
        goOn(lend, heard: !waiters.isEmpty)
    }

    func unlend(_ name: String, reason: Reason) {
        guard let lend = all[name] else { return }
        endTurn(lend, ControlFailure("unknown_task", "\(name)'s tab closed or went back to the user, so nothing ran"))
        lend.inbox.releaseSettleWaiters()
        all[name] = nil
        if let page = lend.page {
            page.lent = false
            page.onDownload = nil
            Task { await driven(page).agentRelease() }
        }
        log(name, ["event": "unlent", "reason": JSON(reason.rawValue)])
        switch reason {
        case .user: onToast?("Stopped lending \(name)", .done)
        case .agent: onToast?("Claude gave back \(name)", .done)
        case .crashed: onToast?("Stopped lending \(name): the page crashed", .problem)
        case .closed, .run: break
        }
        onChange?()
    }

    // hush-agent asks about a lend before each read, so two asks can land during one wake and both wait on it.
    private func need(_ lend: Lend) async throws {
        let name = lend.name
        guard lend.page?.asleep != false || needs[name] != nil else { return }
        let waking = needs[name] ?? Task { [onNeed] in await onNeed?(lend) ?? false }
        needs[name] = waking
        let up = await waking.value
        needs[name] = nil
        guard all[name] === lend else {
            throw ControlFailure("unknown_task", "\(name)'s tab closed or went back to the user before its page came up, so answer from the other tabs")
        }
        guard up, lend.page != nil else {
            throw ControlFailure("tab_asleep", "\(name)'s tab had no live page and its page didn't load within 10 s, so answer from the other tabs and tell the user which one you couldn't read")
        }
    }

    // WebKit has no CDP session to cut under a running step, so each wk verb that moves the page asks the lend the way task.act does.
    func driving(_ verb: String, name: String, args: [String: JSON]) async throws -> (Lend, HushPage) {
        guard let lend = all[name] else {
            throw ControlFailure("unknown_task", "no tab is lent as \(name), the user lends one with Cmd+Shift+L")
        }
        try await need(lend)
        guard let page = lend.page else {
            throw ControlFailure("tab_asleep", "\(name)'s tab has no page, so answer from the other tabs and tell the user which one you couldn't read")
        }
        let run = args["run"]?.string
        // Reads still work while the user has the tab. A script's own reads count as steps, so a running one stops here, and
        // after a hand back nothing moves the page until the chat has heard of it.
        if let driver = lend.driver, run == driver, lend.drive.isUsers || lend.handedBack,
           args["script"]?.bool == true || ["input", "load", "go", "close"].contains(verb) {
            throw heldFailure(lend)
        }
        switch verb {
        case "dialog":
            throw ControlFailure("lent_tab", "\(name) is the user's own tab, so its dialogs are the user's to answer")
        case "size":
            throw ControlFailure("lent_tab", "\(name) is the user's own tab, so its size is the user's to set")
        case "input", "load", "go", "close":
            switch TabDrive.act(lend.drive, allowed: lend.mode == .actions, driver: lend.driver, caller: run) {
            case .success(let drive):
                if verb == "close" { throw ControlFailure("lent_tab", "\(name) is the user's own tab, so it stays open") }
                start(lend, drive)
            case .failure(let refusal):
                throw failure(refusal, lend)
            }
        case "stage" where args["mark"] != nil:
            switch lend.access(for: run) {
            case "drive": break
            case "taken": throw failure(.takenOver, lend)
            default: throw ControlFailure("lent_tab", "\(name) is the user's own tab, so tell the user in chat what to do")
            }
        default:
            break
        }
        return (lend, page)
    }

    func pageClosed(_ page: HushPage) {
        if let lend = lend(for: page) { unlend(lend.name, reason: .closed) }
    }

    func pageMoved(_ page: HushPage, to space: String) {
        guard let lend = lend(for: page), lend.space != space else { return }
        lend.space = space
        onChange?()
    }

    // hush-agent drives a lent tab with the task verbs, so each one gets its lent meaning here. Nil means not a task verb.
    func handle(_ verb: String, name: String, args: [String: JSON], client: Int) async throws -> JSON? {
        if verb == "task.start" {
            throw ControlFailure("bad_name", "lent- names belong to tabs the user lends, so read one with snapshot and screenshot without task_start")
        }
        guard verb.hasPrefix("task."), verb != "task.list" else { return nil }
        guard let lend = all[name] else {
            throw ControlFailure("unknown_task", "no tab is lent as \(name), the user lends one with Cmd+Shift+L")
        }
        switch verb {
        case "task.doing":
            // A held call sends its line too, and nothing of it runs until the user hands the tab back.
            guard lend.drive != .taken else { return [:] }
            let next = ClaudeDoing.next(lend.doing, tool: args["tool"]?.string ?? "", doing: args["doing"]?.string)
            if next != lend.doing {
                lend.doing = next
                onChange?()
            }
            return [:]
        case "task.lent":
            try await need(lend)
            var reply: [String: JSON] = ["task": JSON(name), "space": JSON(lend.space), "mode": JSON(lend.access(for: args["run"]?.string)),
                                         "url": JSON(lend.page?.url?.absoluteString), "title": JSON(lend.page?.title)]
            // Nothing tells the agent a lend ended, so it knows a name lent again to another tab by its page.
            if let page = lend.page { reply["page"] = JSON(driven(page).agentID) }
            return .object(reply)
        case "task.pages":
            try await need(lend)
            return ["targetIDs": [JSON(try targetID(lend))], "lent": true]
        case "task.act":
            let run = args["run"]?.string, waits = args["wait"]?.bool == true
            if waits, let driver = lend.driver, run == driver, lend.drive.isUsers {
                return try await lend.inbox.waitForHandBack(client: client, call: try args.required("call")) { waitingChanged(lend) }
            }
            switch TabDrive.act(lend.drive, allowed: lend.mode == .actions, driver: lend.driver, caller: run) {
            case .success(let drive):
                start(lend, drive)
                guard lend.handedBack, run == lend.driver else { return [:] }
                lend.handedBack = false
                // An agent that sends no wait can't pass the hand back on, so its step runs.
                return waits ? handedBackReply(lend) : [:]
            case .failure(let refusal):
                throw failure(refusal, lend)
            }
        case "task.events":
            await lend.inbox.settle(args["settle_ms"]?.number)
            return ["events": .array(lend.inbox.take())]
        case "task.approve":
            let summary = try AgentInbox.text(args, key: "summary")
            let wait = AgentInbox.waitSeconds(args)
            switch TabDrive.ask(lend.drive, summary, driver: lend.driver, caller: args["run"]?.string) {
            case .success(let drive):
                if let reply = lend.inbox.takeMissed("approval", summary) {
                    lend.handedBack = false
                    return reply
                }
                if let page = lend.page, !driven(page).agentStaged { throw AgentHost.lost }
                return try await ask(lend, drive, summary: summary, wait: wait, client: client, call: args["call"]?.string)
            case .failure(.readOnly), .failure(.otherChat):
                throw ControlFailure("lent_tab", "\(name) is the user's own tab, so tell the user in chat what to do")
            case .failure(let refusal):
                throw failure(refusal, lend)
            }
        case "task.log":
            log(name, try AgentInbox.logEntry(args))
            return ["logged": true]
        case "task.suspend":
            return ["suspended": JSON(name)]
        case "task.end":
            unlend(name, reason: .agent)
            return ["ended": JSON(name), "lent": true]
        case "task.open":
            throw ControlFailure("lent_tab", "\(name) is the user's own tab, so it can't open pages")
        case "task.handoff":
            throw ControlFailure("lent_tab", "\(name) is the user's own tab, so tell the user in chat what to do")
        default:
            return nil
        }
    }

    private func start(_ lend: Lend, _ drive: TabDrive) {
        guard drive != lend.drive else { return }
        lend.drive = drive
        log(lend.name, ["event": "driving", "run": JSON(lend.driver)])
        if let driver = lend.driver { onDrive?(driver) }
        onChange?()
    }

    private func ask(_ lend: Lend, _ drive: TabDrive, summary: String, wait: TimeInterval, client: Int, call: String?) async throws -> JSON {
        if drive != lend.drive {
            lend.drive = drive
            lend.inbox.forgetMissed()
            log(lend.name, ["event": "approval", "summary": JSON(summary)])
            onAsk?(lend, summary)
            onChange?()
        }
        return try await lend.inbox.waitForAnswer(wait: wait, timeout: ControlFailure(
            "approval_pending", "the user hasn't answered in \(Int(wait)) s. The tab keeps waiting in Hush, so call approve again with the same summary and ref to keep waiting."),
            client: client, call: call)
    }

    func drop(_ failure: ControlFailure, where matches: (AskWaiter) -> Bool) {
        for lend in all.values where lend.inbox.drop(failure, where: matches) { waitingChanged(lend) }
    }

    private func heldFailure(_ lend: Lend) -> ControlFailure {
        switch lend.drive {
        case .asking(let summary): failure(.waiting(summary), lend)
        case .taken: failure(.takenOver, lend)
        case .reading, .driving:
            ControlFailure("paused", lend.did.map { "\($0) on \(lend.name), so nothing ran" } ?? "the user had \(lend.name) and handed it back, so nothing ran")
        }
    }

    private func failure(_ refusal: TabDrive.Refusal, _ lend: Lend) -> ControlFailure {
        let name = lend.name
        switch refusal {
        case .readOnly:
            return ControlFailure("read_only", "the user lent \(name) read-only, so only snapshot and screenshot work. Ask the user to pick Allow Claude to Act on the tab if the job needs clicks.")
        case .otherChat:
            return ControlFailure("read_only", "\(name) is lent to an Ask Claude chat, so only that chat acts in it and only snapshot and screenshot work here.")
        case .waiting(let summary):
            return ControlFailure("paused", "\(name) waits on the user's OK for \"\(summary)\", so nothing ran. It runs again when the user clicks the outlined control or presses Reject.")
        case .takenOver:
            return ControlFailure("paused", "the user took over \(name) in Hush, so nothing ran. Snapshot and screenshot still read it, and it stays paused until the user hands it back.")
        }
    }

    func rows(for caller: String?) -> [JSON] {
        var rows: [JSON] = []
        for lend in all.values.sorted(by: { $0.name < $1.name }) {
            var pages: [JSON] = []
            if let page = lend.page {
                pages = [["targetID": JSON(driven(page).agentID), "url": JSON(page.url?.absoluteString), "title": JSON(page.title)]]
            }
            var row: [String: JSON] = ["name": JSON(lend.name), "space": JSON(lend.space), "state": "lent",
                                       "mode": JSON(lend.access(for: caller)), "pages": .array(pages)]
            if case .asking(let summary) = lend.drive { row["approval"] = JSON(summary) }
            row["answered"] = JSON(lend.inbox.unread("approval"))
            rows.append(.object(row))
        }
        return rows
    }

    private func targetID(_ lend: Lend) throws -> String {
        guard let page = lend.page else { throw ControlFailure("no_target_id", "\(lend.name) has no page yet") }
        return driven(page).agentID
    }

    private func log(_ name: String, _ entry: [String: JSON]) {
        AgentInbox.appendLog(entry, task: name, root: root)
    }
}
