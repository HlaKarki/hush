import AppKit
import HushCore

// Named agent tasks. Each has a Space, an allowlist, a hidden window with its pages, and a folder with task.json and
// log.jsonl. hush-agent drives the pages through the wk verbs, and this side keeps the rest.
@MainActor
final class AgentHost {
    @MainActor
    final class LiveTask {
        var record: TaskRecord
        let window: AgentWindow
        // The control connection that started or took the task. Nil once it closes and the unclaimed timer runs.
        var holder: Int?
        // Outlives the holder's connection, so a pop-up opened while nobody holds the task gets what the other pages have.
        fileprivate var scripts: PageScripts?
        var unclaimed: DispatchWorkItem?
        // What hush-agent can't see through a page, like a navigation Hush stopped, waits here for task.events.
        let inbox = AgentInbox()
        // Why the user holds the task, "user", "handoff" or "approval". Hush refuses the agent's actions until the user
        // hands it back.
        var paused: String? {
            didSet {
                guard paused != oldValue else { return }
                taken = paused == "user" || paused != nil && taken
                window.settleHands()
            }
        }
        // The user took the page over, and it stays theirs through an ask of Claude's until they hand it back.
        fileprivate(set) var taken = false
        // The task's pages ask the user what their own tabs ask. An approval's page keeps Claude's limits, since the user only makes the click Claude staged.
        var usersHave: Bool { isDone || taken || paused == "handoff" && had != nil }
        // What the agent asked of the user, while the task waits on the user's answer.
        var ask: Ask?
        var handoff: String? { ask?.kind == .handoff ? ask?.text : nil }
        var approval: String? { ask?.kind == .approval ? ask?.text : nil }
        // The user can see or hold the task, so it must not sleep under the user.
        var withUser: Bool { paused != nil || window.isInCard }
        // Claude ended the task while the user saw or held its page, so the page stays and is the user's alone.
        var isDone: Bool { record.state == .ended }
        // The user took the page over before Claude was done, so it stays until they close it.
        fileprivate(set) var kept = false
        // The page takes the user's clicks and keys.
        var isUsers: Bool { paused != nil || isDone }
        // The agent never came back, so the task sleeps once the user is off its page.
        fileprivate var overdue = false
        // A call waits for Hand back. A handoff or approval shows itself instead.
        var waiting: Bool { paused == "user" && inbox.awaitsHandBack }
        // Stays true until the hold ends, so the user gets one notice per hold.
        fileprivate var toldWaiting = false
        // The user gave the page back and no call heard it, so the next step hears of it instead of running.
        fileprivate var handedBack = false
        // What the user did with an ask when they gave the page back, so the next step isn't just told it was handed back.
        fileprivate var did: String?
        // Set from an act to the drain that ends the call, for an older agent that never says which call ended.
        fileprivate var inCall = false
        // The calls in progress of an agent that does, so one call's end never ends another's.
        fileprivate var calls: Set<RunningCall> = []
        // The page the user last had in the card during this hold, which a hand back names.
        fileprivate weak var had: HushPage?
        // The Ask Claude run that started or last joined the task, so its sidebar row folds the task in.
        var run: String?
        // Stays true for workingFor after a call, so the mark doesn't flicker while the agent thinks.
        fileprivate(set) var working = false
        // Claude moves the page itself, so nobody else has it or is asked about it.
        var atWork: Bool { (working || !calls.isEmpty) && ask == nil && paused == nil }
        fileprivate(set) var doing: String?
        fileprivate var rest: DispatchWorkItem?
        // A page changes many times per load, so each host gets checked against the Spaces' sites once.
        var landed: Set<String> = []

        init(record: TaskRecord, window: AgentWindow) {
            self.record = record
            self.window = window
        }
    }

    private let root: URL
    private unowned let engine: HushEngine
    private let spaces: Spaces
    private let sites: SiteLog
    private(set) var live: [String: LiveTask] = [:]
    // Tasks Claude ended whose page the user still has. No agent reaches one, and an update doesn't wait for it.
    private(set) var done: [String: LiveTask] = [:]
    // A start reads the saved record before its profile loads and joins live only after, so an end in between would be undone.
    private var starting: [String: Int] = [:]
    // A start joins live only after its profile loads, so a client that leaves before then is noted here and its start gives up.
    private var gone: Set<Int> = []
    let lends: Lends
    private var dialogTimers: [ObjectIdentifier: DispatchWorkItem] = [:]
    // hush-agent answers dialogs through a wk verb. One that never does would freeze its page, so Hush cancels it. An agent
    // may think for a minute before it answers, so the wait is long.
    var dialogTimeout: TimeInterval = 120
    // A hidden page's process runs in the background, where it is slower, so an acting call keeps the task's pages
    // visible this long. An agent thinks between calls, so the lease outlasts a typical pause.
    var awakeFor: TimeInterval = 30
    var workingFor: TimeInterval = 30
    // A test holds a suspend's answer after its pages close, so a call can start while hush-agent still waits on it.
    var suspendHold: TimeInterval = 0
    private let unclaimedAfter: TimeInterval
    // The sidebar lists live tasks, so it redraws when one starts, ends, sleeps, shows or pauses.
    var onChange: (() -> Void)?
    // An ask tells the user outside the window. A nil ask takes the notice back.
    var onAsk: ((_ task: String, _ space: String, _ ask: Ask?) -> Void)?
    // A call waits on a page the user holds. A nil onAsk takes this notice back too.
    var onWaiting: ((_ task: String, _ space: String) -> Void)?
    // Whether the task's page is in front of the user, who then needs no notice.
    var userSees: (String) -> Bool = { _ in false }
    var onToast: ((String) -> Void)?
    // Writes a line to one control connection. A page reports its changes this way, since nothing else tells hush-agent.
    var push: ((Data, Int) -> Void)?
    // The scripts each connection sent, which run in every page it drives, so no connection's reach a page another one drives.
    private var prepared: [Int: PageScripts] = [:]
    private var drivenDialogs: [ObjectIdentifier: (dialog: PageDialog, reply: (PageDialogAnswer) -> Void)] = [:]
    // The ids each task's driven pages had at the last change, so a close can be told to hush-agent.
    private var drivenIDs: [String: [String]] = [:]

    typealias PageScripts = (script: String, hook: String)

    struct RunningCall: Hashable {
        let client: Int
        let id: String
    }

    struct Ask: Equatable {
        enum Kind: String { case handoff, approval }
        let kind: Kind
        let text: String
        var frame: String? = nil

        // A step held behind the ask hears these words, so it knows why the page may have changed.
        func did(yes: Bool) -> String {
            switch (kind, yes) {
            case (.handoff, true): "the user pressed Done on the handoff \"\(text)\""
            case (.handoff, false): "the user pressed Cancel on the handoff \"\(text)\""
            case (.approval, true): "the user clicked the outlined control to approve \"\(text)\""
            case (.approval, false): "the user pressed Reject on \"\(text)\""
            }
        }

        var lost: String {
            switch kind {
            case .handoff: "the page for the handoff \"\(text)\" closed before the user finished"
            case .approval: "the outlined control for \"\(text)\" left its page before the user answered"
            }
        }
    }

    init(root: URL, engine: HushEngine, spaces: Spaces, sites: SiteLog, unclaimedAfter: TimeInterval) {
        self.root = root
        self.engine = engine
        self.spaces = spaces
        self.sites = sites
        self.unclaimedAfter = unclaimedAfter
        lends = Lends(root: root)
    }

    // Returns nil for verbs that aren't task or Space verbs.
    func handle(_ request: ControlRequest, client: Int) async throws -> JSON? {
        let args = request.args
        if let name = args["name"]?.string, Lends.isLent(name),
           let reply = try await lends.handle(request.verb, name: name, args: args, client: client) {
            return reply
        }
        switch request.verb {
        case "spaces.list":
            return .array(spaces.list.map { space in
                ["id": JSON(space.id), "name": JSON(space.name), "profile": JSON(space.profile),
                 "loaded": JSON(spaces.isLoaded(space)), "sharesWith": .array(spaces.sharing(space.id).map { JSON($0.id) })]
            })
        case "task.start":
            let allow = args["allow"]?.array?.compactMap(\.string) ?? []
            return try await start(try args.required("name"), space: try args.required("space"), allow: allow,
                                   client: client, take: args["take"]?.bool ?? false, run: args["run"]?.string)
        case "task.list":
            return await list(for: args["run"]?.string)
        case "task.end":
            let name: String = try args.required("name")
            // A page the user sees or has stays with them.
            if let task = live[name], task.window.isInCard || task.usersHave, !task.window.pages.isEmpty { return finish(task) }
            return try end(name)
        case "task.doing":
            let task = try liveTask(try args.required("name"))
            // A held task refuses the agent's acts, so the line keeps what it showed when the user took over.
            guard task.paused == nil else { return [:] }
            let next = ClaudeDoing.next(task.doing, tool: args["tool"]?.string ?? "", doing: args["doing"]?.string)
            if next != task.doing {
                task.doing = next
                onChange?()
            }
            return [:]
        case "task.act":
            let task = try liveTask(try args.required("name"))
            if args["wait"]?.bool == true { return try await act(task, client: client, call: try args.required("call")) }
            // An agent that asks without wait expects to hear at once.
            if task.paused != nil { throw pausedFailure(task) }
            try checkHolder(task, client)
            worked(task)
            // This is all the word an older agent gets of a hand back, so its later steps run.
            task.handedBack = false
            task.inCall = true
            task.window.wake(for: awakeFor)
            return [:]
        case "task.unwait":
            let call: String = try args.required("call")
            dropWaiters { $0.client == client && $0.call == call }
            for task in live.values { endCalls(task) { $0 == RunningCall(client: client, id: call) } }
            return [:]
        case "task.suspend":
            let reply = try suspend(try args.required("name"), reason: args["reason"]?.string ?? "idle", client: client)
            if suspendHold > 0 { try? await Task.sleep(for: .seconds(suspendHold)) }
            return reply
        case "task.pages":
            let task = try liveTask(try args.required("name"))
            // A tab an agent page just opened is still on its way into the agent browser, so let that finish first.
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            return ["targetIDs": .array(targetIDs(task).map { JSON($0) })]
        case "task.open":
            let task = try liveTask(try args.required("name"))
            try checkHolder(task, client)
            if task.paused != nil || task.handedBack { throw pausedFailure(task) }
            let url = args["url"]?.string.flatMap(URL.init(string:)) ?? URL(string: "about:blank")!
            try AllowList.refuseFile(url)
            let page = task.window.open(url)
            task.window.wake(for: awakeFor)
            return ["targetID": JSON(driven(page).agentID)]
        case "task.events":
            let task = try liveTask(try args.required("name"))
            try checkHolder(task, client)
            worked(task)
            task.inCall = false
            await task.inbox.settle(args["settle_ms"]?.number)
            try checkStillHolds(task, client)
            return ["events": .array(task.inbox.take())]
        case "task.handoff", "task.approve":
            let task = try liveTask(try args.required("name"))
            let kind: Ask.Kind = request.verb == "task.handoff" ? .handoff : .approval
            let key = kind == .handoff ? "message" : "summary"
            let text = try AgentInbox.text(args, key: key)
            let wait = AgentInbox.waitSeconds(args)
            try checkHolder(task, client)
            // An approved page has moved on and lost its stage, so this comes before the stage check.
            if let reply = takeMissed(task, kind, text) { return reply }
            // The stage's frame can leave before the ask lands, and then the user's click could never answer it.
            if kind == .approval, !task.window.pages.contains(where: { driven($0).agentStaged }) { throw Self.lost }
            if kind == .handoff, task.window.pages.isEmpty { throw Self.pageLost }
            let frame = kind == .approval ? frameLine(task) : nil
            return try await ask(task, Ask(kind: kind, text: text, frame: frame), wait: wait, client: client, call: args["call"]?.string)
        case "wk.prepare":
            let scripts = (script: try args.required("script") as String, hook: try args.required("hook") as String)
            prepared[client] = scripts
            for task in live.values where task.holder == client {
                task.scripts = scripts
                prepare(task)
            }
            return ["engine": "webkit"]
        case let verb where verb.hasPrefix("wk."):
            return try await drive(String(verb.dropFirst(3)), args, client: client)
        case "task.log":
            let name: String = try args.required("name")
            _ = try liveTask(name)
            log(name, try AgentInbox.logEntry(args))
            return ["logged": true]
        default:
            return nil
        }
    }

    func start(_ name: String, space query: String, allow: [String], client: Int, take: Bool, run: String? = nil) async throws -> JSON {
        if let problem = TaskStore.nameProblem(name) { throw ControlFailure("bad_name", problem) }
        if let problem = allow.lazy.compactMap(AllowList.problem).first { throw ControlFailure("bad_allow", problem) }
        let space = try spaces.named(query)
        if let task = live[name] { return try await rejoin(task, space: space, allow: allow, client: client, take: take, run: run) }
        starting[name, default: 0] += 1
        defer {
            starting[name, default: 1] -= 1
            if starting[name] == 0 { starting[name] = nil }
            if starting.isEmpty { gone = [] }
        }
        let saved: TaskRecord?
        do { saved = try TaskStore.read(name, root: root) } catch {
            Log.line("task \(name) has an unreadable task.json, so it starts over: \(error)")
            saved = nil
        }
        // A task left "running" on disk means Hush crashed, so it resumes like a suspended one.
        let resumes = saved.map { $0.state != .ended } ?? false
        if resumes, let saved, saved.space != space.id {
            throw ControlFailure("space_mismatch", "task \(name) belongs to the \(saved.space) Space")
        }
        let profile = try await spaces.profileForAgent(of: space)
        guard !gone.contains(client) else { throw ControlFailure("client_gone", "the agent that asked for task \(name) left before it started") }
        // Another start for this name may have finished while the profile loaded.
        if let task = live[name] { return try await rejoin(task, space: space, allow: allow, client: client, take: take, run: run) }
        closeDone(name)

        let window = AgentWindow(engine: engine, profile: profile, id: "hush-task-\(name)", title: "\(name) in \(space.name)",
                                 downloads: root.appending(path: "\(name)/downloads"), dialogs: self)
        window.allow = AllowList(allow)
        // The user can leave a page on a file, and an agent resumes the task, so that page stays closed.
        let urls = resumes ? (saved?.pages ?? []).compactMap(URL.init(string:)).filter { !AllowList.isFile($0) } : []
        let record = TaskRecord(name: name, space: space.id, allow: allow, state: .running, pages: urls.map(\.absoluteString),
                                created: resumes ? saved?.created ?? Date() : Date())
        let task = LiveTask(record: record, window: window)
        task.holder = client
        task.scripts = prepared[client]
        task.run = run
        window.onTake = { [weak self, weak task] page in
            guard let self, let task else { return }
            self.take(page, in: task)
        }
        for url in urls.isEmpty ? [URL(string: "about:blank")!] : urls { window.open(url) }
        // A hidden page's renderer runs at background priority and starves under load, so a new task's pages take an acting call's lease before Playwright attaches.
        window.wake(for: awakeFor)
        window.onBlocked = { [weak self, weak task] url in
            guard let self, let task else { return }
            self.report(task, ["type": "blocked", "url": JSON(url.absoluteString)])
        }
        window.onLanded = { [weak self, weak task] url in
            guard let self, let task else { return }
            self.landed(task, url)
            // A task's page follows links under the user, so the strip's address and picker follow each one.
            self.onChange?()
        }
        window.onRefused = { [weak self, weak task] refusal in
            guard let self, let task else { return }
            self.refused(task, refusal)
        }
        window.usersHave = { [weak task] in task?.usersHave ?? false }
        window.onShown = { [weak task] page in
            if task?.paused != nil { task?.had = page }
        }
        window.onDownload = { [weak self, weak task] download in
            guard let self, let task else { return }
            self.downloaded(task, download)
        }
        // Playwright treats a crashed page as gone for good, so Hush closes it and the agent opens a new one.
        window.onCrashed = { [weak self, weak task] page, crash in
            guard let self, let task else { return }
            self.report(task, ["type": "crashed", "url": JSON(page.url?.absoluteString ?? "about:blank"), "reason": JSON(crash.rawValue)])
            if task.usersHave || task.window.isInCard && task.window.shown === page { self.onToast?("Claude's page crashed, so Hush closed it") }
            // The engine is still inside its crash report here, so the close waits a turn.
            DispatchQueue.main.async { page.close() }
        }
        live[name] = task
        window.onPagesChanged = { [weak self, weak task] in
            guard let self, let task else { return }
            self.save(task)
            self.notePages(task)
            self.onChange?()
            // A page that closed or whose process ended never posts its stage's loss, so the ask ends once no page holds the stage.
            if !task.window.pages.contains(where: { driven($0).agentStaged }) { self.lose(task, .approval) }
            if task.window.pages.isEmpty { self.emptied(task) }
        }
        drivenIDs[name] = task.window.pages.map { driven($0).agentID }
        save(task)
        onChange?()
        log(name, ["event": JSON(resumes ? "resumed" : "started"), "space": JSON(space.id), "pages": JSON(urls.count)])
        return try await info(task, resumed: resumes, client: client)
    }

    private func rejoin(_ task: LiveTask, space: Space, allow: [String], client: Int, take: Bool, run: String?) async throws -> JSON {
        guard task.record.space == space.id else {
            throw ControlFailure("space_mismatch", "task \(task.record.name) runs in the \(task.record.space) Space")
        }
        if let holder = task.holder, holder != client {
            guard take else { throw held(task, hint: ", pass take: true to take it over") }
            let waiters = task.inbox.takeWaiters() + task.inbox.takeHandBackWaiters()
            waiters.finish(.failure(held(task)))
            task.inbox.releaseSettleWaiters()
            waitingChanged(task)
        }
        if task.holder != client {
            task.holder = client
            endScripts(task)
            // A page keeps the last holder's scripts until others replace them, so a holder that sent none puts empty ones in.
            task.scripts = prepared[client] ?? task.scripts.map { _ in ("", "") }
            prepare(task)
        }
        // A session that starts the task reads its page fresh.
        task.handedBack = false
        task.inCall = false
        endCalls(task) { $0.client != client }
        task.unclaimed?.cancel()
        task.unclaimed = nil
        task.overdue = false
        task.window.wake(for: awakeFor)
        if task.run != run {
            task.run = run
            onChange?()
        }
        if task.record.allow != allow {
            task.record.allow = allow
            task.window.allow = AllowList(allow)
            save(task)
            log(task.record.name, ["event": "allow", "allow": .array(allow.map { JSON($0) })])
        }
        return try await info(task, resumed: true, client: client)
    }

    func liveTasks(in space: String) -> [String] {
        live.values.filter { $0.record.space == space }.map(\.record.name).sorted()
    }

    func list(for caller: String? = nil) async -> JSON {
        var rows: [JSON] = []
        for record in TaskStore.all(root: root) where live[record.name] == nil {
            rows.append(["name": JSON(record.name), "space": JSON(record.space), "state": JSON(record.state.rawValue),
                         "allow": .array(record.allow.map { JSON($0) }),
                         "pages": .array(record.pages.map { ["url": JSON($0)] })])
        }
        for task in live.values.sorted(by: { $0.record.name < $1.record.name }) {
            var pages: [JSON] = []
            for page in task.window.pages {
                pages.append(["targetID": JSON(driven(page).agentID), "url": JSON(page.url?.absoluteString),
                              "title": JSON(page.title)])
            }
            rows.append(["name": JSON(task.record.name), "space": JSON(task.record.space),
                         "state": JSON(task.paused == nil ? "running" : "paused"), "handoff": JSON(task.handoff),
                         "approval": JSON(task.approval), "answered": JSON(task.inbox.unread("approval")),
                         "allow": .array(task.record.allow.map { JSON($0) }), "pages": .array(pages)])
        }
        return .array(rows + lends.rows(for: caller))
    }

    func end(_ name: String) throws -> JSON {
        guard let task = live[name] else {
            if starting[name] != nil { throw ControlFailure("task_busy", "task \(name) is still starting, so end it once task_start answers") }
            return try endSaved(name)
        }
        retire(task, ControlFailure("task_closed", "task \(name) ended while this call waited for the user, so nothing ran"))
        task.window.close()
        onChange?()
        return ["ended": JSON(name)]
    }

    // The row's X, End Task and Close. Claude's next call for the task hears that the user closed it.
    func endByUser(_ name: String) {
        if done[name] != nil { return closeDone(name) }
        guard let task = live[name] else { return }
        task.record.closedByUser = true
        retire(task, Self.closedByUser(name))
        task.window.close()
        onChange?()
    }

    private static func closedByUser(_ name: String) -> ControlFailure {
        ControlFailure("task_closed", "the user closed task \(name) in Hush, so stop here and start it again only if they ask")
    }

    private func finish(_ task: LiveTask) -> JSON {
        let name = task.record.name
        task.kept = task.usersHave
        clearStage(task)
        retire(task, ControlFailure("task_closed", "task \(name) ended while this call waited for the user, so nothing ran"))
        task.paused = nil
        task.window.onPagesChanged = { [weak self, weak task] in
            guard let self, let task else { return }
            if task.window.pages.isEmpty { self.closeDone(name) } else { self.onChange?() }
        }
        task.window.settleHands()
        done[name] = task
        onChange?()
        return ["ended": JSON(name)]
    }

    private func closeDone(_ name: String) {
        guard let task = done.removeValue(forKey: name) else { return }
        task.window.onPagesChanged = nil
        task.window.close()
        onChange?()
    }

    func closeDone(in space: String) {
        for task in done.values where task.record.space == space { closeDone(task.record.name) }
    }

    // Out of live, no agent reaches the task and no update waits for it.
    private func retire(_ task: LiveTask, _ failure: ControlFailure) {
        let name = task.record.name
        live[name] = nil
        drivenIDs[name] = nil
        task.unclaimed?.cancel()
        task.rest?.cancel()
        task.working = false
        task.window.onPagesChanged = nil
        task.record.state = .ended
        task.record.pages = []
        log(name, task.record.closedByUser == true ? ["event": "ended", "by": "user"] : ["event": "ended"])
        write(task.record)
        release(task, failure)
    }

    // The window shows a task that runs and one that is done the same way.
    func listed(_ name: String) -> LiveTask? { live[name] ?? done[name] }

    var all: [LiveTask] { Array(live.values) + done.values }

    private func missing(_ name: String, _ reason: String) -> ControlFailure {
        let record = TaskStore.nameProblem(name) == nil ? try? TaskStore.read(name, root: root) : nil
        return record?.closedByUser == true ? Self.closedByUser(name) : ControlFailure("unknown_task", reason)
    }

    // A suspended task lives only in its task.json, so ending it rewrites the file and loads none of its pages.
    private func endSaved(_ name: String) throws -> JSON {
        guard TaskStore.nameProblem(name) == nil, var record = try? TaskStore.read(name, root: root), record.state != .ended else {
            throw missing(name, "no running or suspended task \(name)")
        }
        record.state = .ended
        record.pages = []
        log(name, ["event": "ended"])
        write(record)
        return ["ended": JSON(name)]
    }

    // An agent that went quiet frees the task's pages, and task.start brings them back where they were.
    func suspend(_ name: String, reason: String, client: Int) throws -> JSON {
        let task = try liveTask(name)
        try checkHolder(task, client)
        if !task.inbox.downloading.isEmpty { throw ControlFailure("task_busy", "task \(name) has a download running") }
        if task.window.pages.contains(where: \.holdsDialog) { throw ControlFailure("task_busy", "task \(name) has a dialog open") }
        if task.withUser { throw ControlFailure("task_busy", "the user has task \(name) open in Hush") }
        suspend(task, reason: reason)
        task.window.close()
        return ["suspended": JSON(name), "pages": JSON(task.record.pages.count)]
    }

    // Quit closes every page, so each task keeps its URLs and picks up there when hush-agent starts it again.
    func suspendAll() {
        for task in live.values { suspend(task, reason: "quit") }
    }

    // A task whose agent went away keeps running for a while, so a restarted hush-agent can pick it up as it was.
    func clientClosed(_ client: Int) {
        if !starting.isEmpty { gone.insert(client) }
        prepared[client] = nil
        dropWaiters { $0.client == client }
        for task in live.values { endCalls(task) { $0.client == client } }
        for task in live.values where task.holder == client {
            task.holder = nil
            task.inCall = false
            armUnclaimed(task)
        }
    }

    private func armUnclaimed(_ task: LiveTask) {
        let timer = DispatchWorkItem { [weak self, weak task] in
            guard let self, let task, self.live[task.record.name] === task else { return }
            // The page can't go while the user looks at it, so it goes when they leave it.
            if task.window.isInCard { task.overdue = true } else { self.letSleep(task) }
        }
        task.unclaimed = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + unclaimedAfter, execute: timer)
    }

    private func letSleep(_ task: LiveTask) {
        suspend(task, reason: "unclaimed")
        task.window.close()
    }

    // An approval's only button is Reject, because the user approves by clicking the outlined control itself.
    func togglePause(_ name: String) {
        guard let task = live[name] else { return }
        if let ask = task.ask { return answer(task, yes: ask.kind == .handoff) }
        if task.paused == nil { pause(task, reason: "user") } else { handBack(task) }
    }

    private func handBack(_ task: LiveTask) {
        task.did = nil
        if !task.inbox.awaitsHandBack {
            task.handedBack = true
            if !task.inCall, task.calls.isEmpty { onToast?("Claude isn't waiting on this page") }
        }
        resume(task)
    }

    // A step planned before the user had the page would run on a changed one, so the agent hears of the hand back first.
    private func act(_ task: LiveTask, client: Int, call: String) async throws -> JSON {
        try checkHolder(task, client)
        worked(task)
        let was = task.atWork
        task.calls.insert(RunningCall(client: client, id: call))
        if task.atWork != was { onChange?() }
        if task.paused != nil {
            return try await task.inbox.waitForHandBack(client: client, call: call) { waitingChanged(task) }
        }
        task.window.wake(for: awakeFor)
        guard task.handedBack else { return [:] }
        task.handedBack = false
        return handedBackReply(task)
    }

    private func endCalls(_ task: LiveTask, where ended: (RunningCall) -> Bool) {
        let left = task.calls.filter { !ended($0) }
        guard left.count < task.calls.count else { return }
        let was = task.atWork
        task.calls = left
        if task.atWork != was { onChange?() }
    }

    // The agent moves to the page the user had. With none to name, it stays on its own.
    private func handedBackReply(_ task: LiveTask) -> JSON {
        var reply: [String: JSON] = ["handed_back": true]
        if let did = task.did { reply["did"] = JSON(did) }
        if let page = task.had, task.window.pages.contains(where: { $0 === page }) {
            reply["url"] = JSON(page.url?.absoluteString)
            reply["page"] = JSON(driven(page).agentID)
        }
        return .object(reply)
    }

    private func waitingChanged(_ task: LiveTask) {
        if task.waiting {
            tellWaiting(task)
        } else {
            if task.toldWaiting, task.ask == nil { onAsk?(task.record.name, spaceName(task), nil) }
            task.toldWaiting = false
        }
        onChange?()
    }

    // Once per hold, and only for a user who is somewhere else.
    private func tellWaiting(_ task: LiveTask) {
        guard task.waiting, !task.toldWaiting, !userSees(task.record.name) else { return }
        task.toldWaiting = true
        onWaiting?(task.record.name, spaceName(task))
    }

    // The user may have left a page that Claude waits on, that is done, or whose agent never came back.
    func userMoved() {
        for task in live.values {
            tellWaiting(task)
            // Telling one task's news can put another to sleep first.
            if task.overdue, !task.window.isInCard, live[task.record.name] === task { letSleep(task) }
        }
        for task in done.values where !task.kept && !task.window.isInCard { closeDone(task.record.name) }
        lends.userMoved()
    }

    // A call nobody reads must not hold the strip orange or swallow the user's answer.
    private func dropWaiters(where matches: (AskWaiter) -> Bool) {
        let failure = ControlFailure("cancelled", "the agent stopped waiting for the user")
        for task in live.values where task.inbox.drop(failure, where: matches) {
            task.inCall = false
            waitingChanged(task)
        }
        lends.drop(failure, where: matches)
    }

    // Nothing can answer a closed task, so its waiting calls fail and its notice goes.
    private func release(_ task: LiveTask, _ failure: ControlFailure) {
        if task.ask != nil || task.toldWaiting { onAsk?(task.record.name, spaceName(task), nil) }
        task.ask = nil
        (task.inbox.takeWaiters() + task.inbox.takeHandBackWaiters()).finish(.failure(failure))
        task.inbox.releaseSettleWaiters()
        endScripts(task)
    }

    private func endScripts(_ task: LiveTask) {
        for page in task.window.pages { driven(page).agentEndScripts() }
    }

    private func takeMissed(_ task: LiveTask, _ kind: Ask.Kind, _ text: String) -> JSON? {
        guard task.ask == nil, let reply = task.inbox.takeMissed(kind.rawValue, text) else { return nil }
        // The answer brings a fresh read, so it tells of any hand back too.
        task.handedBack = false
        task.window.wake(for: awakeFor)
        return reply
    }

    private func ask(_ task: LiveTask, _ ask: Ask, wait: TimeInterval, client: Int, call: String?) async throws -> JSON {
        let name = task.record.name
        try checkHolder(task, client)
        if let current = task.ask, current.kind != ask.kind {
            throw ControlFailure("task_waiting", "task \(name) already waits on the user for the \(current.kind.rawValue) \"\(current.text)\", so wait for that answer first")
        }
        // The agent staged the control in a page the user may be using right now, so the user's hold comes first.
        if ask.kind == .approval, task.ask == nil, task.paused != nil { throw pausedFailure(task) }
        if task.ask != ask {
            if let old = task.ask, old.text != ask.text {
                task.inbox.takeWaiters().finish(.failure(ControlFailure("ask_replaced", "a newer \(ask.kind.rawValue) \"\(ask.text)\" took this one's place on task \(name), and nobody answered \"\(old.text)\"")))
            }
            task.inbox.forgetMissed()
            if task.paused == nil { task.had = task.window.isInCard ? task.window.shown : nil }
            task.paused = ask.kind.rawValue
            task.ask = ask
            log(name, ["event": JSON(ask.kind.rawValue), ask.kind == .handoff ? "message" : "summary": JSON(ask.text)])
            onAsk?(name, spaceName(task), ask)
            onChange?()
        }
        let again = ask.kind == .handoff ? "call handoff again" : "call approve again with the same summary and ref"
        return try await task.inbox.waitForAnswer(wait: wait, timeout: ControlFailure(
            "\(ask.kind.rawValue)_pending", "the user hasn't answered in \(Int(wait)) s. The task keeps waiting in Hush, so \(again) to keep waiting, or check task_list."),
            client: client, call: call)
    }

    // With no page left there is nothing to hand back or to sign in on, so the task is Claude's again.
    private func emptied(_ task: LiveTask) {
        lose(task, .handoff)
        guard task.paused != nil else { return }
        task.did = "the page the user had is gone"
        if !task.inbox.awaitsHandBack { task.handedBack = true }
        resume(task)
    }

    // The page or the outlined control that an ask needs went away, so the user can never answer the ask and the bar drops it.
    func lose(_ task: LiveTask, _ kind: Ask.Kind) {
        guard let ask = task.ask, ask.kind == kind else { return }
        let (event, failure) = kind == .approval ? ("approval_lost", Self.lost) : ("handoff_lost", Self.pageLost)
        let waiters = task.inbox.takeWaiters()
        task.ask = nil
        task.did = ask.lost
        task.handedBack = waiters.isEmpty
        if waiters.isEmpty { report(task, ["type": JSON(event)]) } else { log(task.record.name, ["event": JSON(event)]) }
        onAsk?(task.record.name, spaceName(task), nil)
        resume(task, quietly: true)
        if task.window.isInCard { task.window.takeBack(wakeFor: awakeFor) }
        leaseForReply(task, waiters)
        waiters.finish(.failure(failure))
    }

    // The agent takes its outline off when it hears the answer, so Hush does it once no agent will hear one.
    private func clearStage(_ task: LiveTask) {
        for page in task.window.pages where driven(page).agentStaged { driven(page).agentUnstage() }
    }

    static let pageLost = ControlFailure("handoff_lost", "the page closed before the user finished, so open it again and call handoff again if the step still needs the user")

    static let lost = ControlFailure("approval_lost", "the control you staged is no longer on its page, so take a new snapshot and call approve again if the step still needs the user's OK")

    // A call still waiting gets the answer, and an answer that comes after every call gave up goes into the task's events.
    func answer(_ task: LiveTask, yes: Bool) {
        guard let ask = task.ask else { return }
        let name = task.record.name
        let waiters = task.inbox.takeWaiters()
        let page = (task.window.shown ?? task.window.pages.last)?.url
        let url = page?.absoluteString
        // The user just worked on this page, which is usually a sign-in, so the site counts as used in the task's Space.
        if ask.kind == .handoff, yes { sites.note(page, in: task.record.space) }
        task.ask = nil
        let word = switch (ask.kind, yes) {
        case (.handoff, true): "done"
        case (.handoff, false): "cancelled"
        case (.approval, true): "approved"
        case (.approval, false): "rejected"
        }
        task.did = ask.did(yes: yes)
        let event = "\(ask.kind.rawValue)_\(yes ? "done" : word)"
        let reply: JSON = ["answer": JSON(word), "url": JSON(url)]
        if waiters.isEmpty { task.inbox.miss(ask.kind.rawValue, ask.text, event: event, reply: reply) }
        task.handedBack = waiters.isEmpty
        log(name, ["event": JSON(event)])
        if task.holder == nil { clearStage(task) }
        onAsk?(name, spaceName(task), nil)
        resume(task, quietly: true)
        // An approved control stays on Claude's page so the user sees what it did; every other answer takes the user back.
        if task.window.isInCard, !(ask.kind == .approval && yes) { task.window.takeBack(wakeFor: awakeFor) }
        leaseForReply(task, waiters)
        waiters.finish(.success(reply))
    }

    // hush-agent reads the page as soon as a waiting call gets its answer, and a hidden page's renderer starves under load, so the answer gives the pages an acting call's lease.
    private func leaseForReply(_ task: LiveTask, _ waiters: [AskWaiter]) {
        if !waiters.isEmpty { task.window.wake(for: awakeFor) }
    }

    private func frameLine(_ task: LiveTask) -> String? {
        task.window.pages.lazy.compactMap { page in driven(page).agentStagedFrame.map { (page.url, $0) } }.first
            .flatMap { FrameSite.line(page: $0, frame: $1) }
    }

    private func spaceName(_ task: LiveTask) -> String {
        spaces.find(task.record.space)?.name ?? task.record.space
    }

    private func pause(_ task: LiveTask, reason: String) {
        guard task.paused == nil else { return }
        task.had = task.window.isInCard ? task.window.shown : nil
        task.paused = reason
        report(task, ["type": "paused", "reason": JSON(reason)])
        onChange?()
    }

    // An ask's answer already tells the agent the task runs again, so it skips the resumed event.
    private func resume(_ task: LiveTask, quietly: Bool = false) {
        guard task.paused != nil else { return }
        task.paused = nil
        if !quietly { report(task, ["type": "resumed"]) }
        if task.toldWaiting {
            task.toldWaiting = false
            onAsk?(task.record.name, spaceName(task), nil)
        }
        let waiters = task.inbox.takeHandBackWaiters()
        if !waiters.isEmpty {
            // These calls hear of the hand back now, so a later step doesn't hear of it again.
            task.handedBack = false
            task.window.wake(for: awakeFor)
            waiters.finish(.success(handedBackReply(task)))
        }
        onChange?()
    }

    private func pausedFailure(_ task: LiveTask) -> ControlFailure {
        let name = task.record.name
        if task.paused == nil {
            return ControlFailure("paused", task.did.map { "\($0) on task \(name), so nothing ran" } ?? "the user had task \(name)'s page and handed it back, so nothing ran")
        }
        if let message = task.handoff {
            return ControlFailure("paused", "Task \(name) waits on the user for the handoff \"\(message)\", so nothing ran. It runs again when the user presses Done.")
        }
        if let summary = task.approval {
            return ControlFailure("paused", "Task \(name) waits on the user's OK for \"\(summary)\", so nothing ran. It runs again when the user clicks the outlined control or presses Reject.")
        }
        return ControlFailure("paused", "the user took over task \(name) in Hush, so nothing ran. It stays paused until the user hands it back, and task_list shows when it runs again.")
    }

    private func suspend(_ task: LiveTask, reason: String) {
        live[task.record.name] = nil
        drivenIDs[task.record.name] = nil
        task.unclaimed?.cancel()
        if task.ask != nil {
            task.ask = nil
            onAsk?(task.record.name, spaceName(task), nil)
            task.inbox.takeWaiters().finish(.failure(ControlFailure("task_gone", "task \(task.record.name) was suspended (\(reason)) before the user answered")))
        }
        release(task, ControlFailure("task_closed", "task \(task.record.name) was suspended (\(reason)) while this call waited for the user, so nothing ran"))
        task.window.onPagesChanged = nil
        task.record.pages = currentURLs(task)
        task.record.state = .suspended
        log(task.record.name, ["event": "suspended", "reason": JSON(reason), "pages": JSON(task.record.pages.count)])
        write(task.record)
        onChange?()
    }

    private func report(_ task: LiveTask, _ event: [String: JSON]) {
        task.inbox.report(.object(event))
        var entry = event
        entry["event"] = entry.removeValue(forKey: "type")
        log(task.record.name, entry)
    }

    // A page on a site another Space owns is signed out here, so the agent hears which Space holds the sign-in.
    private func landed(_ task: LiveTask, _ url: URL) {
        guard let host = url.host()?.lowercased(), !host.isEmpty, task.landed.insert(host).inserted,
              let owner = owner(of: url, besides: task.record.space) else { return }
        report(task, ["type": "owned", "url": JSON(url.absoluteString), "host": JSON(host), "space": JSON(owner.name)])
    }

    // A Space on the task's own profile holds the same sign-ins, so it never counts as another owner.
    private func owner(of url: URL, besides current: String) -> Space? {
        guard let id = LinkRouter.matched(url, in: spaces.list, current: current), !spaces.group(current).contains(id) else { return nil }
        return spaces.list.first { $0.id == id }
    }

    private func ownedSites(_ allow: [String], space: String) -> [JSON] {
        allow.compactMap { entry in
            guard entry != "*" else { return nil }
            let host = entry.hasPrefix("*.") ? String(entry.dropFirst(2)) : entry
            guard let url = URL(string: entry.contains("://") ? entry : "https://\(host)"),
                  let owner = owner(of: url, besides: space) else { return nil }
            return ["site": JSON(entry), "space": JSON(owner.name)]
        }
    }

    // A task's page reads the profile's notifications grant and the engine names only the posting page's address, so a task page there takes the refusal.
    func refuseNote(_ note: SiteNote) -> Bool {
        func address(_ page: HushPage) -> Substring? { page.url.map { CommandRows.page($0.absoluteString) } }
        guard let posted = note.page.map({ CommandRows.page($0.absoluteString) }),
              let task = live.values.first(where: { task in
                  task.window.browser.profile === note.home && task.window.pages.contains { address($0) == posted }
              }) else { return false }
        // The note could come from the user's own page at that address, like the user's mail, so it posts.
        let taskPages = live.values.flatMap(\.window.pages)
        let theUsers = engine.browsers.contains { browser in
            browser.profile === note.home
                && browser.pages.contains { page in address(page) == posted && !taskPages.contains { $0 === page } }
        }
        if theUsers {
            Log.line("a task's page and a page of the user's share a notification's address, so it posted")
            return false
        }
        Log.line("a task's page posted a notification, which was refused")
        note.closed(byUser: false)
        refused(task, .permission(["notifications"], origin: note.origin.flatMap { URL(string: "/", relativeTo: $0)?.absoluteString } ?? String(posted)))
        return true
    }

    private func refused(_ task: LiveTask, _ refusal: PageRefusal) {
        switch refusal {
        case .permission(let kinds, let origin):
            report(task, ["type": "refused", "kind": "permission", "detail": JSON(kinds.joined(separator: ", ")), "origin": JSON(origin)])
        case .signIn(let authority):
            report(task, ["type": "refused", "kind": "signin", "detail": JSON(authority)])
        case .externalApp(let name):
            report(task, ["type": "refused", "kind": "app", "detail": JSON(name)])
        case .fileChooser:
            report(task, ["type": "refused", "kind": "filechooser"])
        case .extensionAsk(let name):
            report(task, ["type": "refused", "kind": "extension", "detail": JSON(name)])
        case .popup(let site):
            report(task, ["type": "refused", "kind": "popup", "detail": JSON(site)])
        case .menu(let origin):
            report(task, ["type": "refused", "kind": "menu", "origin": JSON(origin)])
        }
    }

    private func downloaded(_ task: LiveTask, _ download: PageDownload) {
        task.inbox.track(download)
        report(task, download.event)
        task.inbox.settleIfIdle()
    }

    private func worked(_ task: LiveTask) {
        guard task.paused == nil else { return }
        task.rest?.cancel()
        let rest = DispatchWorkItem { [weak self, weak task] in
            task?.working = false
            task?.doing = nil
            self?.onChange?()
        }
        task.rest = rest
        DispatchQueue.main.asyncAfter(deadline: .now() + workingFor, execute: rest)
        guard !task.working else { return }
        task.working = true
        onChange?()
    }

    private func checkHolder(_ task: LiveTask, _ client: Int) throws {
        if task.holder == nil { throw ControlFailure("task_held", "no agent session holds task \(task.record.name), so call task.start first") }
        if task.holder != client { throw held(task) }
    }

    // While a call waits, its task can change hands, or end and leave its page to the user, and then the answer is no longer the caller's.
    private func checkStillHolds(_ task: LiveTask, _ client: Int) throws {
        let name = task.record.name
        guard live[name] === task else { throw missing(name, "no running task \(name)") }
        try checkHolder(task, client)
    }

    private func held(_ task: LiveTask, hint: String = "") -> ControlFailure {
        ControlFailure("task_held", "another agent session holds task \(task.record.name)\(hint)")
    }

    private func liveTask(_ name: String) throws -> LiveTask {
        guard let task = live[name] else { throw missing(name, "no running task \(name)") }
        return task
    }

    private func currentURLs(_ task: LiveTask) -> [String] {
        task.window.pages.compactMap { $0.url?.absoluteString }.filter { $0 != "about:blank" && !$0.isEmpty }
    }

    private func info(_ task: LiveTask, resumed: Bool, client: Int) async throws -> JSON {
        let used = await usedSites(task)
        try checkStillHolds(task, client)
        return ["task": JSON(task.record.name), "space": JSON(task.record.space),
                "targetIDs": .array(targetIDs(task).map { JSON($0) }), "resumed": JSON(resumed), "paused": JSON(task.paused),
                "owned": .array(ownedSites(task.record.allow, space: task.record.space)), "used": .array(used)]
    }

    // A site no Space owns has no owner to name, so the agent hears which Spaces the user used it in.
    private func usedSites(_ task: LiveTask) async -> [JSON] {
        let space = task.record.space
        let group = spaces.group(space)
        let log = await sites.settled()
        return task.record.allow.compactMap { entry -> JSON? in
            guard let host = SpaceSites.host(ofAllowed: entry), let url = URL(string: "https://\(host)"),
                  LinkRouter.matched(url, in: spaces.list, current: space) == nil else { return nil }
            let holders = log.holders(of: host, besides: group).compactMap { holder in
                spaces.list.first { $0.id == holder.space }.map { (name: $0.name, last: holder.last.timeIntervalSince1970) }
            }
            guard !holders.isEmpty else { return nil }
            self.log(task.record.name, ["event": "used", "site": JSON(entry), "spaces": .array(holders.map { JSON($0.name) })])
            let here = group.compactMap { log.last(of: host, in: $0) }.max()
            return ["site": JSON(entry), "here": here.map { JSON($0.timeIntervalSince1970) } ?? .null,
                    "spaces": .array(holders.map { ["space": JSON($0.name), "last": JSON($0.last)] })]
        }
    }

    private func targetIDs(_ task: LiveTask) -> [String] {
        task.window.pages.map { driven($0).agentID }
    }

    private func save(_ task: LiveTask) {
        task.record.pages = currentURLs(task)
        write(task.record)
    }

    // A reader that sees a new state here looks for the event that made it, so callers append the log line first.
    private func write(_ record: TaskRecord) {
        do { try TaskStore.write(record, root: root) } catch {
            Log.line("FAIL task.json for \(record.name) failed to write: \(error)")
        }
    }

    private func log(_ task: String, _ entry: [String: JSON]) {
        AgentInbox.appendLog(entry, task: task, root: root)
    }

    func logRead(_ entry: [String: JSON]) {
        do { try TaskStore.appendRead(entry, root: root) } catch {
            Log.line("FAIL reads.jsonl failed to write: \(error)")
        }
    }

    func logEdit(_ entry: [String: JSON]) {
        do { try TaskStore.appendEdit(entry, root: root) } catch {
            Log.line("FAIL edits.jsonl failed to write: \(error)")
        }
    }

    private func owner(of page: HushPage) -> String? {
        live.values.first { task in task.window.pages.contains { $0 === page } }?.record.name
    }

    // MARK: Driven pages

    private func prepare(_ task: LiveTask) {
        for page in task.window.pages { prepare(page, in: task) }
    }

    private func prepare(_ page: HushPage, in task: LiveTask) {
        guard let scripts = task.scripts else { return }
        driven(page).agentPrepare(script: scripts.script, hook: scripts.hook)
    }

    // Each page gets the task's scripts before its first load, and its own reports go to whoever holds the task.
    private func take(_ page: HushPage, in task: LiveTask) {
        let name = task.record.name
        let driven = driven(page)
        prepare(page, in: task)
        let allows = page.allows
        page.allows = { [weak driven] url in
            let ok = allows?(url) ?? true
            if !ok { driven?.agentBlocked(url) }
            return ok
        }
        driven.onAgentEvent = { [weak self, weak driven] event in
            guard let self, let task = self.live[name] else { return }
            // Only Hush's own stage script posts this, from a trusted click on the outlined control.
            if event["type"]?.string == "approved" {
                if task.approval != nil { self.answer(task, yes: true) }
                return
            }
            if event["type"]?.string == "stage_lost" { return self.lose(task, .approval) }
            // Hush's own reports, like a dialog or an address change, come here without the page the rig adds to its own.
            var event = event
            if event["page"] == nil, let id = driven?.agentID { event["page"] = JSON(id) }
            self.send(task, event)
        }
    }

    private func send(_ task: LiveTask, _ event: [String: JSON]) {
        guard let holder = task.holder else { return }
        send(event, task: task.record.name, to: [holder])
    }

    private func send(_ event: [String: JSON], task name: String, to clients: Set<Int>) {
        guard let push, !clients.isEmpty else { return }
        var event = event
        event["task"] = JSON(name)
        guard let line = ControlCodec.line(["event": .object(event)]) else { return Log.line("FAIL agent: an event couldn't be written as JSON") }
        for client in clients { push(line, client) }
    }

    private func notePages(_ task: LiveTask) {
        let name = task.record.name
        let now = task.window.pages.map { driven($0).agentID }
        let before = drivenIDs[name] ?? []
        drivenIDs[name] = now
        for id in now where !before.contains(id) { send(task, ["type": "page", "page": JSON(id)]) }
        for id in before where !now.contains(id) { send(task, ["type": "closed", "page": JSON(id)]) }
    }

    private func drive(_ verb: String, _ args: [String: JSON], client: Int) async throws -> JSON {
        let name: String = try args.required("name")
        if Lends.isLent(name) { return try await driveLent(verb, args, name: name, client: client) }
        let task = try liveTask(name)
        try checkHolder(task, client)
        let id: String = try args.required("page")
        if verb == "stage", args["mark"] != nil || args["gone"] != nil, StageHold.lookup, StageHold.seconds > 0 {
            Log.line("stage: a test holds the page lookup \(StageHold.seconds) s")
            try? await Task.sleep(for: .seconds(StageHold.seconds))
        }
        guard let page = task.window.pages.first(where: { driven($0).agentID == id }) else {
            let known = task.window.pages.map { driven($0).agentID }.joined(separator: ", ")
            throw ControlFailure("unknown_page", "task \(task.record.name) has no page \(id), its pages are \(known.isEmpty ? "none" : known)")
        }
        // Reads still work while the user has the page, but no step may move it. A script's own reads count as steps,
        // and a page just handed back takes none until the agent has heard of it.
        if task.paused != nil || task.handedBack,
           args["script"]?.bool == true || ["input", "load", "go", "close", "size"].contains(verb) {
            throw pausedFailure(task)
        }
        if verb == "dialog" { return try answerDialog(task, page, args) }
        worked(task)
        if verb == "size" {
            task.window.wake(for: awakeFor)
            return try resize(task, page, args)
        }
        let shots = root.appending(path: "\(task.record.name)/shots")
        if verb == "close" { return try await driven(page).agent(verb, args, shots: shots) }
        do {
            let answer = try await task.window.during(awakeFor) { try await driven(page).agent(verb, args, shots: shots) }
            try checkStillHolds(task, client)
            return answer
        } catch {
            // A script can throw what the page got after the task changed hands, so a failed call is checked too.
            try checkStillHolds(task, client)
            throw error
        }
    }

    // A lent tab stays in the user's window, so the agent drives it where it is and its reports go to every agent reading it.
    private func driveLent(_ verb: String, _ args: [String: JSON], name: String, client: Int) async throws -> JSON {
        let (lend, page) = try await lends.driving(verb, name: name, args: args)
        let driven = driven(page)
        let id: String = try args.required("page")
        guard driven.agentID == id else {
            throw ControlFailure("unknown_page", "\(name) has no page \(id), its page is \(driven.agentID)")
        }
        guard let scripts = prepared[client] else { throw ControlFailure("not_prepared", "call wk.prepare before driving \(name)") }
        lend.clients.insert(client)
        driven.agentLend(script: scripts.script)
        driven.onAgentEvent = { [weak self, weak lend] event in
            guard let self, let lend, self.lends.all[lend.name] === lend else { return }
            // Only Hush's own stage script posts this, from a trusted click on the outlined control.
            if event["type"]?.string == "approved" {
                if case .asking = lend.drive { self.lends.answer(lend.name, yes: true) }
                return
            }
            if event["type"]?.string == "stage_lost" { return self.lends.lose(lend.name) }
            self.send(event, task: lend.name, to: lend.clients)
        }
        let result: Result<JSON, Error>
        do { result = .success(try await driven.agent(verb, args, shots: root.appending(path: "\(name)/shots"))) } catch { result = .failure(error) }
        guard lends.all[name] === lend else {
            throw ControlFailure("unknown_task", "\(name)'s tab closed or went back to the user before this call ended")
        }
        return try result.get()
    }

    private func resize(_ task: LiveTask, _ page: HushPage, _ args: [String: JSON]) throws -> JSON {
        guard let width = args["width"]?.number?.rounded(), let height = args["height"]?.number?.rounded(),
              (240...3840).contains(width), (240...2400).contains(height) else {
            throw ControlFailure("bad_args", "a page is 240 to 3840 wide and 240 to 2400 high")
        }
        if task.window.isInCard, page === task.window.shown {
            throw ControlFailure("size_refused", "the page shows in Hush's card, which sets its size, so size it once it leaves the card")
        }
        task.window.resize(page, to: NSSize(width: width, height: height))
        log(task.record.name, ["event": "sized", "page": JSON(driven(page).agentID), "width": JSON(width), "height": JSON(height)])
        return ["width": JSON(width), "height": JSON(height)]
    }

    private func answerDialog(_ task: LiveTask, _ page: HushPage, _ args: [String: JSON]) throws -> JSON {
        let key = ObjectIdentifier(page)
        guard let open = drivenDialogs.removeValue(forKey: key) else {
            throw ControlFailure("no_dialog", "the page has no dialog open, so check events for one Hush dismissed")
        }
        dialogTimers.removeValue(forKey: key)?.cancel()
        let accept = args["accept"]?.bool ?? false
        let text = open.dialog.kind == .prompt ? (args["text"]?.string ?? open.dialog.defaultText ?? "") : nil
        open.reply(accept ? .accept(text: text) : .cancel)
        driven(page).onAgentEvent?(["type": "dialog_closed"])
        log(task.record.name, ["event": "dialog_answered", "accept": JSON(accept)])
        return ["answered": JSON(accept ? "accepted" : "dismissed")]
    }

    private static func playwrightKind(_ kind: PageDialog.Kind) -> String {
        kind == .beforeUnload ? "beforeunload" : kind.rawValue
    }
}

extension AgentHost: PageDialogPresenter {
    func present(_ dialog: PageDialog, from page: HushPage, reply: @escaping (PageDialogAnswer) -> Void) {
        let name = owner(of: page)
        if let name { log(name, ["event": "dialog", "kind": JSON(dialog.kind.rawValue), "message": JSON(dialog.message)]) }
        drivenDialogs[ObjectIdentifier(page)] = (dialog, reply)
        var event: [String: JSON] = ["type": "dialog", "kind": JSON(Self.playwrightKind(dialog.kind)), "message": JSON(dialog.message)]
        if dialog.kind == .prompt { event["default"] = JSON(dialog.defaultText ?? "") }
        driven(page).onAgentEvent?(event)
        let timer = DispatchWorkItem { [weak self] in
            guard let self else { return reply(.cancel) }
            self.dialogTimers[ObjectIdentifier(page)] = nil
            self.drivenDialogs[ObjectIdentifier(page)] = nil
            // hush-agent still holds the dialog, and Playwright refuses every evaluation on the page until it drops it.
            if let name, let task = self.live[name] {
                self.report(task, ["type": "dialog_timeout", "kind": JSON(dialog.kind.rawValue), "message": JSON(dialog.message)])
            }
            reply(.cancel)
            driven(page).onAgentEvent?(["type": "dialog_closed", "timeout": true])
        }
        dialogTimers.removeValue(forKey: ObjectIdentifier(page))?.cancel()
        dialogTimers[ObjectIdentifier(page)] = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + dialogTimeout, execute: timer)
    }

    func dismissDialog(from page: HushPage) {
        dialogTimers.removeValue(forKey: ObjectIdentifier(page))?.cancel()
        if drivenDialogs.removeValue(forKey: ObjectIdentifier(page)) != nil {
            driven(page).onAgentEvent?(["type": "dialog_closed"])
        }
    }

    func withdraw(from page: HushPage) {
        dismissDialog(from: page)
    }
}

extension PageDownload {
    var event: [String: JSON] {
        var event: [String: JSON] = ["type": "download", "state": JSON(state.rawValue), "url": JSON(url), "path": JSON(path)]
        if let reason { event["reason"] = JSON(reason) }
        return event
    }
}
