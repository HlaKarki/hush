import AppKit
import HushCore
import ImageIO
import UniformTypeIdentifiers

// Ask Claude jobs from the command bar. Each runs claude -p with only the hush tools, and its sidebar row follows it.
@MainActor
final class ClaudeRuns {
    typealias Origin = SavedChats.Origin
    // Where a chat goes when its own tab is closed: the shown tab and its Space.
    typealias Move = (origin: Origin, space: Space)

    @MainActor
    final class Run {
        let number: Int
        let name: String
        // A reply to a chat whose tab closed moves the chat to the shown tab, so these three follow it.
        fileprivate(set) var space: String
        fileprivate(set) var spaceName: String
        let folder: URL
        // claude finds a session by its folder, so the recordings sit apart where a removed chat can take them along.
        let recordings: URL
        fileprivate(set) var origin: Origin?
        let created: Date
        // When the user or a repeat last asked the chat something, which decides the chats a launch keeps.
        fileprivate(set) var used: Date
        // The name the user gave the chat, nil for the question's own title, and whether its row sits under Pinned.
        fileprivate(set) var title: String?
        fileprivate(set) var pinned = false
        // Every place the chat's name shows reads this, so a rename moves the header, the dropdown, its banners and its script row together.
        var shownTitle: String { title.map(Title.folded) ?? model.title }
        // The tab this turn lent. lent is true when the turn made the lend, so it gives the tab back. A tab the user lent stays lent.
        fileprivate(set) var lend: String?
        fileprivate(set) var lent: Bool
        // A saved script records no step from the user's tab, so a chat that acted there has nothing whole to repeat.
        fileprivate(set) var actedInTab = false
        // The tabs the user added for Claude to read beside the chat's own, which every turn reads again.
        fileprivate(set) var tabs: [ChatTab] = []
        // This turn's lend of each added tab that has a page.
        fileprivate(set) var reads: [Read] = []
        fileprivate(set) var model: ClaudeRun
        // The model the user picked on the card for the next turns, or nil for the account's.
        fileprivate(set) var pick: String?
        // The effort the user picked for the next turns, or nil for no --effort flag.
        fileprivate(set) var effort: String?
        fileprivate var current: Spawn?
        // A turn that ended while the panel showed something else, until the panel shows this chat.
        fileprivate(set) var unread = false
        // The saved script this chat's done turns wrote, or the one a replay runs. A script outlives the chat that wrote it, so the id is a UUID.
        fileprivate(set) var script: String?
        // The steps of the chat's done turns, and those of the turn now running, which count only once it ends done.
        fileprivate(set) var steps: [JSON] = []
        fileprivate var turnSteps: [JSON] = []
        // The step a replay broke at, and each of its task names back to the script's, so Claude can pick up there.
        fileprivate(set) var breakAt: Int?
        fileprivate(set) var names: [String: String] = [:]
        // Every acting step of every turn, and which frame each script step got while a replay ran it.
        fileprivate(set) var recording = Recording()
        fileprivate var replayFrames: [Int: Int] = [:]
        // claude finds a session by its folder, and an imported chat's folder stayed where the chat came from, so it takes no new turn.
        fileprivate(set) var imported = false
        // A job that never named a session has nothing to resume, so it can't take a follow-up until Try Again runs it.
        // A replay has no model to ask.
        var takesFollowUps: Bool { !imported && !model.replays && (model.state == .running || model.session != nil) }
        // The answer shows before the process exits, so a turn counts as running until both end.
        var busy: Bool { model.state == .running || current?.finished == false }

        fileprivate init(number: Int, root: URL, recordings: URL, space: Space, job: String, origin: Origin?, lend: String?,
                         lent: Bool, script: String? = nil) {
            self.number = number
            // A colon is outside every task name, so a run's name never matches a task's.
            name = "ask:\(number)"
            self.space = space.id
            spaceName = space.name
            folder = root.appending(path: String(number))
            self.recordings = recordings.appending(path: String(number))
            self.origin = origin
            created = Date()
            used = created
            self.lend = lend
            self.lent = lent
            self.script = script
            model = ClaudeRun(job: job, replays: script != nil)
        }

        fileprivate init(saved: SavedChats.Chat, root: URL, recordings: URL) {
            number = saved.number
            name = "ask:\(saved.number)"
            space = saved.space
            spaceName = saved.spaceName
            folder = root.appending(path: String(saved.number))
            self.recordings = recordings.appending(path: String(saved.number))
            origin = saved.origin
            created = saved.created
            used = saved.used
            title = saved.title
            pinned = saved.pinned == true
            lent = false
            actedInTab = saved.actedInTab
            tabs = saved.tabs ?? []
            model = saved.run
            pick = saved.pick
            effort = saved.effort
            unread = saved.unread
            script = saved.script
            steps = saved.steps
            recording = Recording(frames: saved.frames)
            imported = saved.imported == true
        }

        fileprivate var saved: SavedChats.Chat {
            SavedChats.Chat(number: number, space: space, spaceName: spaceName, origin: origin, created: created, used: used, run: model,
                            pick: pick, effort: effort, unread: unread, script: script, steps: steps, actedInTab: actedInTab, frames: recording.frames,
                            tabs: tabs.isEmpty ? nil : tabs, imported: imported ? true : nil, title: title, pinned: pinned ? true : nil)
        }

        var pid: Int32? { current?.process.map(\.processIdentifier) }
    }

    // One added tab's lend for one turn. made says the turn made the lend, so it ends with the turn, and a tab the user lent stays lent.
    struct Read {
        let tab: String
        let name: String
        let title: String
        let made: Bool
        weak var lend: Lends.Lend?
    }

    // One claude process. A follow-up starts a new one, and news from an older one is dropped.
    @MainActor
    fileprivate final class Spawn {
        var process: Process?
        var lines = LineBuffer(limit: .max)
        var stderr = Data()
        var status: Int32?
        var stdoutClosed = false
        var finished = false
    }

    struct Paths {
        // A test instance names its claude, so it never finds the user's. Any other launch looks each time, since the user may install later.
        var pinnedClaude: URL?
        var home: URL
        // A planted CFFIXED_USER_HOME can set this home, so a child gets it only when the launch named its claude.
        var testHome: String? { pinnedClaude == nil ? nil : home.path }
        var claude: URL {
            pinnedClaude ?? ClaudeLaunch.locate(home: home) { FileManager.default.isExecutableFile(atPath: $0) }
                ?? home.appending(path: ".local/bin/claude")
        }
        var bun: URL
        var agent: URL
        var settings: URL
        var disclaim: URL
        var replay: URL { agent.deletingLastPathComponent().appending(path: "replay.ts") }
    }

    private let root: URL
    private let scripts: ScriptStore
    private let recordings: URL
    private let file: URL
    private let socket: String
    private let paths: Paths
    private unowned let agents: AgentHost
    private(set) var all: [Run] = []
    // Each tab shows one chat in the panel, and "" holds the chat asked with no tab shown. New Chat drops the entry and keeps the run.
    private(set) var chats: [String: String] = [:]
    // Each repeating script's chat, so its next repeat adds a turn there rather than a chat.
    private var repeats: [String: String] = [:]
    // Each tab whose panel the user left open, with its unsent question.
    private(set) var panels: [String: String] = [:]
    // The tabs the user added on a tab that has no chat yet.
    private var drafts: [String: [ChatTab]] = [:]
    // What the user picked on the empty panel, which each chat started from it takes. Nil follows the account.
    private(set) var accountPick: (model: String?, effort: String?) = (nil, nil)
    private var count = 0
    private var changeWaiting = false
    private var keepWaiting = false
    private var written: Data?
    var onChange: (() -> Void)?
    // Called when a turn ends with an answer or a failure, before the change that redraws it.
    var onFinish: ((Run) -> Void)?
    // The tabs a turn read beside its own, so the shell can put back to sleep the ones the turn woke.
    var onTurnEnd: ((_ tabs: [String]) -> Void)?

    init(root: URL, scripts: URL, recordings: URL, file: URL, socket: String, paths: Paths, agents: AgentHost) {
        self.root = root
        self.scripts = ScriptStore(folder: scripts)
        self.recordings = recordings
        self.file = file
        self.socket = socket
        self.paths = paths
        self.agents = agents
        load()
        agents.lends.onDrive = { [weak self] name in
            self?.run(name)?.actedInTab = true
            self?.changed()
        }
    }

    private func load() {
        defer { count = max(count, highestFolder()) }
        guard let data = try? Data(contentsOf: file) else { return sweep(keeping: []) }
        do {
            let (kept, dropped) = try SavedChats.decoded(data).restored()
            all = kept.chats.map { Run(saved: $0, root: root, recordings: recordings) }
            let names = Dictionary(uniqueKeysWithValues: all.map { ($0.number, $0.name) })
            chats = kept.tabs.compactMapValues { names[$0] }
            repeats = kept.repeats.compactMapValues { names[$0] }
            panels = kept.panels
            drafts = kept.panelTabs ?? [:]
            accountPick = (kept.pick, kept.effort)
            count = kept.last
            Log.line("chats: \(all.count) back from chats.json, \(dropped.count) past the limit dropped")
            sweep(keeping: Set(all.map(\.number)))
        } catch {
            // Writing over a file that didn't load would lose its chats, so it moves aside before the next save.
            Log.line("chats.json unreadable: \(error). The old file is at \(JSONFile.moveAside(file).path)")
            sweep(keeping: [])
        }
    }

    // A chat's folder holds claude's working files and the banner ids carry its number, so a new chat starts past every folder.
    private func highestFolder() -> Int {
        [root, recordings].flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] }.compactMap(Int.init).max() ?? 0
    }

    // A chat's recording goes with the chat, so a folder no kept chat names is left over from one that went.
    private func sweep(keeping numbers: Set<Int>) {
        let files = FileManager.default
        for folder in (try? files.contentsOfDirectory(at: recordings, includingPropertiesForKeys: nil)) ?? [] {
            guard Int(folder.lastPathComponent).map(numbers.contains) != true else { continue }
            do { try files.removeItem(at: folder) } catch { Log.line("recording \(folder.lastPathComponent) couldn't be removed: \(error)") }
        }
    }

    // Every change to a chat lands in chats.json within half a second, so a crash loses at most that.
    private func changed() {
        keepSoon()
        onChange?()
    }

    private func keepSoon() {
        guard !keepWaiting else { return }
        keepWaiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated {
                self?.keepWaiting = false
                self?.keep()
            }
        }
    }

    func keep() {
        let saved = SavedChats(last: count, chats: all.map(\.saved), tabs: chats.compactMapValues { run($0)?.number },
                               repeats: repeats.compactMapValues { run($0)?.number }, panels: panels,
                               panelTabs: drafts.isEmpty ? nil : drafts, pick: accountPick.model, effort: accountPick.effort)
        do {
            let data = try saved.encoded()
            guard data != written else { return }
            try data.write(to: file, options: .atomic)
            written = data
        } catch {
            Log.line("FAIL chats.json write failed: \(error)")
        }
    }

    func setPanels(_ panels: [String: String]) {
        guard panels != self.panels else { return }
        self.panels = panels
        keepSoon()
    }

    func setUnread(_ run: Run, _ unread: Bool) {
        guard run.unread != unread else { return }
        run.unread = unread
        keepSoon()
    }

    // A closed tab can't ask its first question, so the tabs added for it leave the file with its panel.
    func keepDrafts(where open: (String) -> Bool) {
        let kept = drafts.filter { $0.key.isEmpty || open($0.key) }
        guard kept.count != drafts.count else { return }
        drafts = kept
        keepSoon()
    }

    // The Ask row shows only where Claude Code is installed.
    var available: Bool { FileManager.default.isExecutableFile(atPath: paths.claude.path) }

    func run(_ name: String) -> Run? { all.first { $0.name == name } }

    func chat(forTab tab: String?) -> Run? { chats[tab ?? ""].flatMap(run) }

    func setChat(_ name: String?, forTab tab: String?) {
        chats[tab ?? ""] = name
        keepSoon()
    }

    // A tab with no chat yet keeps its added tabs beside its unsent question, and the chat it starts takes them.
    func tabs(forTab tab: String?) -> [ChatTab] { chat(forTab: tab)?.tabs ?? drafts[tab ?? ""] ?? [] }

    func setTabs(_ tabs: [ChatTab], forTab tab: String?) {
        guard tabs != self.tabs(forTab: tab) else { return }
        if let run = chat(forTab: tab) {
            run.tabs = tabs
        } else {
            drafts[tab ?? ""] = tabs.isEmpty ? nil : tabs
        }
        keepSoon()
    }

    func tasks(of name: String) -> [AgentHost.LiveTask] {
        agents.live.values.filter { $0.run == name }.sorted { $0.record.name < $1.record.name }
    }

    @discardableResult
    func start(job: String, space: Space, origin: Origin?, lend: String?, lent: Bool, reads: [Read], pick: String?, effort: String?) -> String {
        count += 1
        let run = Run(number: count, root: root, recordings: recordings, space: space, job: job, origin: origin, lend: lend, lent: lent)
        run.pick = pick
        run.effort = effort
        run.reads = reads
        run.tabs = drafts.removeValue(forKey: origin?.tab ?? "") ?? []
        all.append(run)
        chats[origin?.tab ?? ""] = run.name
        Log.line("run \(run.name) starting in \(space.id)")
        spawn(run, session: UUID().uuidString.lowercased(), resume: false)
        return run.name
    }

    // A replay is a chat of its own with no tab, so it never takes the place of a tab's chat.
    func replay(script id: String, space: Space) -> String? {
        guard let title = scripts.read(id)?["title"]?.string else { return nil }
        count += 1
        let run = Run(number: count, root: root, recordings: recordings, space: space, job: title, origin: nil, lend: nil, lent: false,
                      script: id)
        all.append(run)
        Log.line("run \(run.name) replaying a script in \(space.id)")
        spawn(run, session: "", resume: false)
        return run.name
    }

    // A chat the user cleared or one a broken replay handed to Claude can't take the turn, so the repeat starts a chat.
    func repeatScript(_ id: String, space: Space) -> String? {
        if let name = repeats[id], let run = run(name), !run.busy, run.model.again() {
            run.recording = Recording()
            do {
                try FileManager.default.removeItem(at: run.recordings)
            } catch CocoaError.fileNoSuchFile {
            } catch {
                Log.line("run \(name) couldn't empty its recording: \(error)")
            }
            Log.line("run \(name) repeating its script")
            spawn(run, session: "", resume: false, asked: false)
            return name
        }
        let name = replay(script: id, space: space)
        repeats[id] = name
        keepSoon()
        return name
    }

    // hush-agent sends each step as its tool call returns, so the step lands while its turn still runs. A replay's
    // step names its index in the script as at.
    func step(_ name: String, _ step: JSON, at: Int?, title: String?, shot: String?) throws {
        guard let run = run(name) else { throw ControlFailure("unknown_run", "Hush has no run \(name)") }
        guard run.model.state == .running else { return }
        let label = RecordedFrame.label(tool: step["tool"]?.string ?? "step", args: step["args"] ?? [:], site: { site($0, for: run) })
        let frame = record(run, RecordedFrame(label: label, url: step["to"]?.string, title: title, shot: nil), shot: shot)
        keepSoon()
        if run.model.replays {
            if let at, let frame { run.replayFrames[at] = frame }
            return
        }
        run.turnSteps.append(Self.step(step, frame: frame))
    }

    // replay.ts says where it broke just before it ends, so the turn's end can hand the job to Claude.
    func broke(_ name: String, step at: Int, names: [String: String], error: String?, url: String?, title: String?,
               shot: String?) throws {
        guard let run = run(name) else { throw ControlFailure("unknown_run", "Hush has no run \(name)") }
        guard run.model.state == .running, run.model.replays else { return }
        run.breakAt = at
        run.names = Dictionary(names.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        defer { keepSoon() }
        let steps = run.script.flatMap(scripts.steps) ?? []
        let label = steps.indices.contains(at) ? RecordedFrame.label(tool: steps[at]["tool"]?.string ?? "step",
                                                                     args: Self.renamed(steps[at]["args"] ?? [:], names))
            : "Step \(at + 1)"
        let frame = RecordedFrame(label: label, url: url, title: title, shot: nil, broke: error ?? "The replay broke here")
        guard let index = record(run, frame, shot: shot) else { return }
        // A fix replaces the script's shots and Ctrl+X removes them, so the frame keeps a copy of the one it shows.
        guard at > 0, at <= steps.count, let id = run.script, let kept = steps[at - 1]["shot"]?.string else { return }
        let copy = "\(index)-recorded.jpg"
        do {
            try FileManager.default.copyItem(at: scripts.shots(id).appending(path: kept), to: run.recordings.appending(path: copy))
            run.recording.update(index) { $0.recorded = copy }
        } catch {
            Log.line("run \(run.name) couldn't keep the script's shot of step \(at): \(error)")
        }
    }

    // A shot that doesn't decode or write leaves its frame without a picture, since the step itself worked.
    private func record(_ run: Run, _ frame: RecordedFrame, shot: String?) -> Int? {
        guard let index = run.recording.add(frame) else { return nil }
        guard let shot else { return index }
        let file = "\(index).jpg"
        do {
            try FileManager.default.createDirectory(at: run.recordings, withIntermediateDirectories: true)
            try Self.writeShot(shot, to: run.recordings.appending(path: file))
            run.recording.update(index) { $0.shot = file }
        } catch {
            Log.line("run \(run.name) couldn't keep the shot of frame \(index): \(error)")
        }
        return index
    }

    // The agent shoots at the page's own size, so Hush keeps a smaller copy that still reads at the viewer's size.
    private static func writeShot(_ base64: String, to url: URL) throws {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 800,
                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        guard let data = Data(base64Encoded: base64), let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            throw ControlFailure("bad_shot", "the shot isn't a picture")
        }
        guard let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ControlFailure("bad_shot", "the shot couldn't be written")
        }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw ControlFailure("bad_shot", "the shot couldn't be written") }
    }

    private static func step(_ step: JSON, frame: Int?) -> JSON {
        guard case .object(var fields) = step else { return step }
        fields["frame"] = frame.map { JSON($0) }
        return .object(fields)
    }

    private static func renamed(_ args: JSON, _ names: [String: String]) -> JSON {
        guard case .object(var fields) = args else { return args }
        for key in ["name", "task"] {
            if let task = fields[key]?.string, let name = names[task] { fields[key] = .string(name) }
        }
        return .object(fields)
    }

    var savedScripts: [ScriptEntry] { scripts.entries }

    func removeScript(_ id: String) -> [String] {
        let ids = scripts.remove(id)
        for run in all where run.script.map(ids.contains) == true { run.script = nil }
        Log.line("script removed with \(ids.count - 1) older ones of its title")
        changed()
        return ids
    }

    // A ref the agent couldn't name leaves its step unreplayable, so the script stops before it.
    private func save(_ run: Run) {
        // Claude finishes a broken replay on the replay's tasks, so its steps go back under the script's task names.
        run.steps += run.turnSteps.map { step in
            guard case .object(var fields) = step, case .object(var args)? = fields["args"] else { return step }
            for key in ["name", "task"] {
                if let task = args[key]?.string, let name = run.names[task] { args[key] = .string(name) }
            }
            fields["args"] = .object(args)
            return .object(fields)
        }
        let usable = run.steps.prefix { step in
            guard case .object(let refs)? = step["refs"] else { return true }
            return !refs.values.contains(.null)
        }
        guard !usable.isEmpty else { return }
        let id = run.script ?? UUID().uuidString.lowercased()
        let old = scripts.entry(id)
        let entry = ScriptEntry(id: id, title: run.shownTitle, space: run.space, created: run.created, handoff: old?.handoff ?? true,
                                every: old?.every, ran: old?.ran, at: old?.at)
        do {
            try scripts.save(entry, steps: shots(Array(usable), of: run, script: id))
            run.script = id
        } catch {
            Log.line("run \(run.name) couldn't save its script: \(error)")
        }
    }

    // Each step takes the shot of the frame it made, or keeps the one the script had when a replay took none, and the
    // script's shots folder is replaced as a whole so a fixed script holds only its own.
    private func shots(_ steps: [JSON], of run: Run, script id: String) throws -> [JSON] {
        let files = FileManager.default
        let folder = scripts.shots(id)
        let fresh = scripts.freshShots(id)
        try? files.removeItem(at: fresh)
        try files.createDirectory(at: fresh, withIntermediateDirectories: true)
        let out = steps.enumerated().map { index, step -> JSON in
            guard case .object(var fields) = step else { return step }
            let frame = fields.removeValue(forKey: "frame")?.number.flatMap { Int(exactly: $0) }
                .flatMap { run.recording.frames.indices.contains($0) ? run.recording.frames[$0] : nil }
            let source = frame.map { $0.shot.map { run.recordings.appending(path: $0) } }
                ?? fields["shot"]?.string.flatMap { Recording.shot($0, in: folder) }
            if let frame { fields["title"] = JSON(frame.title) }
            fields["shot"] = nil
            if let source {
                do {
                    try files.copyItem(at: source, to: fresh.appending(path: "\(index).jpg"))
                    fields["shot"] = JSON("\(index).jpg")
                } catch {
                    Log.line("run \(run.name) couldn't keep the shot of step \(index + 1): \(error)")
                }
            }
            return .object(fields)
        }
        try scripts.installShots(id)
        return out
    }

    func setHandoff(script id: String, on: Bool) {
        do {
            try scripts.rewrite(id) { $0.handoff = on }
            Log.line("script \(id) \(on ? "asks" : "no longer asks") Claude when it breaks")
        } catch {
            Log.line("script \(id) couldn't change its handoff: \(error)")
        }
        onChange?()
    }

    // A pick starts the script's clock, so Every Day first runs a day after the user picks it, at the minute the user picked it.
    func setRepeat(script id: String, every: ScriptRepeat?, now: Date) {
        let pick = every.map { ScriptRepeat.picked($0, now: now) }
        do {
            try scripts.rewrite(id) { entry in
                entry.every = every
                entry.ran = pick?.ran
                entry.at = pick?.at
            }
            Log.line("script \(id) repeats \(every?.rawValue ?? "never")")
        } catch {
            Log.line("script \(id) couldn't change its repeat: \(error)")
        }
        onChange?()
    }

    func setRepeatTime(script id: String, at minutes: Int, now: Date) {
        guard let entry = scripts.entry(id), let ran = ScriptRepeat.timed(entry, at: minutes, now: now) else {
            return Log.line("script \(id) doesn't repeat by the day, so it keeps its time")
        }
        do {
            try scripts.rewrite(id) { entry in
                entry.ran = ran
                entry.at = minutes
            }
            Log.line("script \(id) repeats at \(minutes / 60):\(String(format: "%02d", minutes % 60))")
        } catch {
            Log.line("script \(id) couldn't change its repeat time: \(error)")
        }
        onChange?()
    }

    func markRan(script id: String, at time: Date) { scripts.markRan(id, at: time) }

    // A replay that broke at a step goes on as a Claude turn on the replay's own tasks, unless its script says not to.
    private func handOff(_ run: Run) -> Bool {
        guard run.model.replays, run.model.state == .failed, let at = run.breakAt, let id = run.script, available else { return false }
        guard let script = scripts.read(id), let steps = script["steps"]?.array, at <= steps.count else {
            Log.line("run \(run.name) couldn't read its script again, so the replay stays failed")
            return false
        }
        guard script["handoff"]?.bool ?? true else { return false }
        let ran = steps.prefix(at).enumerated().map { index, step in Self.step(step, frame: run.replayFrames[index]) }
        let tasks = tasks(of: run.name).map { task in
            ReplayPickUp.Task(name: task.record.name, space: task.record.space, pages: task.window.pages.compactMap { $0.url?.absoluteString })
        }
        let prompt = ReplayPickUp.prompt(job: run.model.job, ran: ran, error: run.model.error ?? "", tasks: tasks, names: run.names)
        guard run.model.handOff(question: ReplayPickUp.question(step: at), prompt: prompt) else { return false }
        run.steps = ran
        Log.line("run \(run.name) hands its job to Claude Code from step \(at + 1)")
        spawn(run, session: UUID().uuidString.lowercased(), resume: false)
        return true
    }

    // A follow-up resumes the run's session in the same folder, since claude finds a session by its folder.
    func followUp(_ name: String, text: String, lend: String?, lent: Bool, reads: [Read], move: Move? = nil) -> Bool {
        guard let run = run(name), canFollowUp(name), let session = run.model.session, run.model.followUp(text) else { return false }
        if let move { moveChat(run, to: move) }
        run.lend = lend
        run.lent = lent
        run.reads = reads
        Log.line("run \(name) follow-up starting")
        spawn(run, session: session, resume: true)
        return true
    }

    // The whole chat goes, Space included, so its prompt, its next script and its row name the Space where the reply ran.
    private func moveChat(_ run: Run, to move: Move) {
        let from = run.origin?.tab ?? ""
        if chats[from] == run.name { chats[from] = nil }
        chats[move.origin.tab] = run.name
        run.tabs.removeAll { $0.tab == move.origin.tab }
        run.origin = move.origin
        run.space = move.space.id
        run.spaceName = move.space.name
        Log.line("run \(run.name) moved to \(move.space.id)")
        keepSoon()
    }

    func canRetry(_ name: String) -> Bool {
        guard let run = run(name), !run.imported else { return false }
        return (run.model.state == .failed || run.model.state == .stopped) && run.current?.finished != false
    }

    // A run with no session has nothing to resume, so its job starts over on a new one.
    func retry(_ name: String, lend: String?, lent: Bool, reads: [Read], move: Move? = nil) -> Bool {
        guard let run = run(name), canRetry(name) else { return false }
        let session = run.model.session
        guard run.model.retry() else { return false }
        if let move { moveChat(run, to: move) }
        run.lend = lend
        run.lent = lent
        run.reads = reads
        Log.line("run \(name) retry starting")
        spawn(run, session: session ?? UUID().uuidString.lowercased(), resume: session != nil)
        return true
    }

    // The settings file can change between turns, so each read goes to the file.
    var accountModel: String? { ClaudeLaunch.model(settings: try? Data(contentsOf: paths.settings)) }

    // The account's model can change later, so a pick of it stays unset and new chats follow the account.
    func pickForNewChats(model: String?) {
        let stored = model == accountModel ? nil : model
        guard stored != accountPick.model else { return }
        accountPick.model = stored
        keepSoon()
    }

    func pickForNewChats(effort: String?) {
        guard effort != accountPick.effort else { return }
        accountPick.effort = effort
        keepSoon()
    }

    func pick(model: String?, for name: String) {
        guard let run = run(name) else { return }
        run.pick = model
        changed()
    }

    func pick(effort: String?, for name: String) {
        guard let run = run(name) else { return }
        run.effort = effort
        changed()
    }

    // A rename keeps the chat's question as the fallback, so an empty title gives it back.
    func rename(_ name: String, to title: String?) {
        guard let run = run(name) else { return }
        run.title = title
        keep()
        changed()
    }

    func pin(_ name: String, _ pinned: Bool) {
        guard let run = run(name) else { return }
        run.pinned = pinned
        keep()
        changed()
    }

    func canFollowUp(_ name: String) -> Bool {
        guard let run = run(name), !run.imported else { return false }
        return run.model.state != .running && run.model.session != nil && run.current?.finished != false
    }

    // A turn the user asked for comes from the chat the user is looking at, so it clears the chat's dot and a repeat keeps it.
    private func spawn(_ run: Run, session: String, resume: Bool, asked: Bool = true) {
        let spawn = Spawn()
        run.current = spawn
        run.used = Date()
        if asked { run.unread = false }
        run.turnSteps = []
        run.breakAt = nil
        run.replayFrames = [:]
        if let lend = run.lend { agents.lends.hand(lend, to: run.name) }
        defer { changed() }
        if let problem = missing(run) {
            run.model.failed(problem)
            finish(run, spawn)
            return
        }
        let process = Process()
        var extra: [ChildEnvironment.Extra: String] = [:]
        let program: URL
        let arguments: [String]
        if let script = run.script, run.model.replays {
            program = paths.bun
            arguments = [paths.replay.path]
            extra = [.socket: socket, .run: run.name, .script: scripts.url(script).path]
        } else {
            let mcp = ClaudeLaunch.mcpConfig(bun: paths.bun.path, agent: paths.agent.path, socket: socket, run: run.name)
            program = paths.claude
            arguments = ClaudeLaunch.arguments(job: run.model.prompt ?? run.model.question, mcpConfig: mcp, session: session, resume: resume,
                                               model: run.pick ?? accountModel, effort: run.effort,
                                               prompt: ClaudeLaunch.prompt(space: run.spaceName, lend: run.lend,
                                                                           reads: run.reads.map { (name: $0.name, title: $0.title) }))
        }
        // macOS counts a child as Hush and opens the guarded profile folder to it, so the program starts as its own app.
        process.executableURL = paths.disclaim
        process.arguments = [program.path] + arguments
        process.currentDirectoryURL = run.folder
        process.environment = ChildEnvironment.own(testHome: paths.testHome, extra: extra)
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        out.fileHandleForReading.readabilityHandler = { [weak self, weak run, weak spawn] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(data, run: run, spawn: spawn) } }
        }
        err.fileHandleForReading.readabilityHandler = { [weak run, weak spawn] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async { MainActor.assumeIsolated { Self.complained(data, run: run, spawn: spawn) } }
        }
        process.terminationHandler = { [weak self, weak run, weak spawn] process in
            let status = process.terminationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.exited(run: run, spawn: spawn, status: status) } }
        }
        do {
            try FileManager.default.createDirectory(at: run.folder, withIntermediateDirectories: true)
            try process.run()
            spawn.process = process
        } catch {
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            run.model.failed("Claude Code didn't start: \(error.localizedDescription)")
            finish(run, spawn)
        }
    }

    // Stopped reads at once, and a run that ignores the polite signal is killed 2 s later.
    func stop(_ name: String) {
        guard let run = run(name), run.model.state == .running else { return }
        run.model.stopped()
        if let process = run.current?.process, process.isRunning {
            process.terminate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        Log.line("run \(name) stopped")
        letGo(run)
        changed()
    }

    func remove(_ name: String) {
        guard let run = run(name) else { return }
        if run.model.state == .running { stop(name) } else { letGo(run) }
        do {
            try FileManager.default.removeItem(at: run.recordings)
        } catch CocoaError.fileNoSuchFile {
        } catch {
            Log.line("run \(name) couldn't remove its recording: \(error)")
        }
        all.removeAll { $0 === run }
        chats = chats.filter { $0.value != name }
        repeats = repeats.filter { $0.value != name }
        changed()
    }

    // claude's exit can come after the last save and would read as a failure, so the chat reads Stopped first.
    func stopAll() {
        for run in all where run.model.state == .running {
            run.model.stopped()
            run.current?.process?.terminate()
        }
    }

    private func missing(_ run: Run) -> String? {
        let files = FileManager.default
        let replays = run.model.replays
        if !replays, !files.isExecutableFile(atPath: paths.claude.path) { return "Claude Code isn't installed at \(paths.claude.path)" }
        if !files.isExecutableFile(atPath: paths.bun.path) { return "Bun isn't installed at \(paths.bun.path)" }
        if !files.isExecutableFile(atPath: paths.disclaim.path) { return "Hush's launcher isn't at \(paths.disclaim.path)" }
        let agent = replays ? paths.replay : paths.agent
        if !files.fileExists(atPath: agent.path) { return "hush-agent isn't at \(agent.path)" }
        // Removing a script from the command bar clears it from the chats that ran it.
        if replays, run.script.map({ !scripts.exists($0) }) ?? true { return "The script is gone" }
        return nil
    }

    private func received(_ data: Data, run: Run?, spawn: Spawn?) {
        guard let run, let spawn, run.current === spawn, !spawn.finished else { return }
        if data.isEmpty {
            spawn.stdoutClosed = true
            if spawn.status != nil { finish(run, spawn) }
            return
        }
        let before = run.model
        for line in spawn.lines.append(data) {
            for event in ClaudeStream.events(line, site: { site($0, for: run) }) { run.model.apply(event) }
        }
        if run.model != before {
            changedSoon()
            keepSoon()
        }
    }

    // A tab with no page yet has no address to read, so it goes by the title the user sees in its chip.
    private func site(_ lend: String, for run: Run) -> String? {
        if let url = agents.lends.all[lend]?.page?.url, url.host() != nil { return ClaudeRun.sourceHost(url.absoluteString) }
        return run.reads.first { $0.name == lend }?.title
    }

    // A streamed answer comes in many small reads, so the sidebar and the card redraw at most every 50 ms.
    private func changedSoon() {
        guard !changeWaiting else { return }
        changeWaiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                self?.changeWaiting = false
                self?.onChange?()
            }
        }
    }

    private static func complained(_ data: Data, run: Run?, spawn: Spawn?) {
        guard let run, let spawn, run.current === spawn, !data.isEmpty else { return }
        spawn.stderr.append(data)
        if spawn.stderr.count > 4096 { spawn.stderr = Data(spawn.stderr.suffix(4096)) }
    }

    // The last stdout lines can arrive after the exit, so the turn ends once both are in, or 2 s after the exit.
    private func exited(run: Run?, spawn: Spawn?, status: Int32) {
        guard let run, let spawn, run.current === spawn else { return }
        spawn.status = status
        if spawn.stdoutClosed { return finish(run, spawn) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak run, weak spawn] in
            guard let self, let run, let spawn else { return }
            self.finish(run, spawn)
        }
    }

    private func finish(_ run: Run, _ spawn: Spawn) {
        guard run.current === spawn, !spawn.finished else { return }
        spawn.finished = true
        for pipe in [spawn.process?.standardOutput, spawn.process?.standardError] {
            (pipe as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        }
        if run.model.state == .running {
            run.model.exited(stderr: String(decoding: spawn.stderr, as: UTF8.self))
        }
        Log.line("run \(run.name) ended \(run.model.state.rawValue), status \(spawn.status.map(String.init) ?? "none")")
        if run.model.state == .done, !run.model.replays, !run.actedInTab { save(run) }
        run.turnSteps = []
        giveBack(run)
        // The chat goes on as Claude's turn, so the broken replay posts no banner.
        if handOff(run) { return }
        if run.model.state == .done || run.model.state == .failed { onFinish?(run) }
        keep()
        onChange?()
    }

    private func letGo(_ run: Run) {
        for task in tasks(of: run.name) { _ = try? agents.end(task.record.name) }
        giveBack(run)
    }

    // A lend the turn made ends with it, and a tab the user lent by hand stays lent without its chat.
    private func giveBack(_ run: Run) {
        let reads = run.reads
        run.reads = []
        // A lend's name is free again once its tab closes, so a read ends only the lend it was made with.
        for read in reads where read.made && agents.lends.all[read.name] === read.lend { end(read.name, madeBy: run) }
        if !reads.isEmpty { onTurnEnd?(reads.map(\.tab)) }
        guard let lend = run.lend else { return }
        if run.lent {
            end(lend, madeBy: run)
            run.lent = false
        } else {
            agents.lends.release(lend)
        }
    }

    // Two chats can read one tab at once, so a lend this turn made goes on as the other turn's until that one ends.
    private func end(_ lend: String, madeBy run: Run) {
        guard let other = all.first(where: { $0 !== run && $0.busy && ($0.lend == lend || $0.reads.contains { $0.name == lend }) }) else {
            return agents.lends.unlend(lend, reason: .run)
        }
        if other.lend == lend { other.lent = true }
        other.reads = other.reads.map { $0.name == lend ? Read(tab: $0.tab, name: $0.name, title: $0.title, made: true, lend: $0.lend) : $0 }
        if agents.lends.all[lend]?.driver == run.name { agents.lends.release(lend) }
    }
}
