import AppKit
import HushCore
import WebKit

@MainActor
final class ChromeFaceHost {
    static let source: String? = Bundle.main.url(forResource: "ChromeFace", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    static let relayPage = "<!doctype html>\n<meta charset=\"utf-8\">\n<title>Hush relay</title>\n"
    static let queueFor: TimeInterval = 30
    static let restAfter: TimeInterval = 1
    static let notesMost = 50
    nonisolated static let logMost = 50
    static let iconMost = 1 << 20
    static let queueMost = 20
    static let wakeTries = 3
    nonisolated static let wakeAgainAfter: TimeInterval = 5

    // No copy holds the profile's key, so only a manifest Hush faced carries it, kept across launches so WebKit never reads a faced build afresh.
    static func pageKey(in dir: URL?) -> String {
        guard let file = dir?.appending(path: "chrome-face-key") else { return UUID().uuidString }
        if let kept = try? String(contentsOf: file, encoding: .utf8), UUID(uuidString: kept) != nil { return kept }
        let made = UUID().uuidString
        do { try Data(made.utf8).write(to: file, options: .atomic) } catch {
            Log.line("webkit: the face's page key wasn't saved: \((error as NSError).code)")
        }
        return made
    }

    static let keyHole = "'HUSH_FACE_PAGE_KEY'"
    static var pageScripts: [String: WKUserScript] = [:]

    // Every frame gets it, since an extension's page inside a tab runs the tab's scripts and not the extension's.
    static func addPageScript(to controller: WKUserContentController, key: String) {
        guard let script = pageScript(key) else { return Log.line("FAIL webkit: no ChromeFace.js in the bundle") }
        guard !controller.userScripts.contains(where: { $0 === script }) else { return }
        controller.addUserScript(script)
    }

    private static func pageScript(_ key: String) -> WKUserScript? {
        if let made = pageScripts[key] { return made }
        guard let source else { return nil }
        let made = WKUserScript(source: source.replacingOccurrences(of: keyHole, with: "'\(key)'"), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
        pageScripts[key] = made
        return made
    }

    enum Applied {
        case faced(original: Data, mark: ChromeFace.Mark)
        case plain
        // Hush's copy no longer holds the manifest Hush faced, so the extension doesn't load.
        case refused
    }

    // Writes the face into a store extension's own copy before WebKit reads it, trusting only the mark Hush keeps in its own list.
    static func apply(at path: String, id: String, mark: ChromeFace.Mark?, key: String, testing: Bool) -> Applied {
        guard let source else {
            Log.line("FAIL webkit: no ChromeFace.js in the bundle")
            return .plain
        }
        let files = FileManager.default
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let dir = root.appending(path: ChromeFace.folder, directoryHint: .isDirectory)
        let rootManifest = root.appending(path: "manifest.json")
        let kept = dir.appending(path: "manifest.json")
        let original: Data
        switch ChromeFace.shipped(mark: mark, root: try? Data(contentsOf: rootManifest), kept: try? Data(contentsOf: kept),
                                  folderInCopy: files.fileExists(atPath: dir.path)) {
        case .manifest(let data):
            original = data
        case .ownFolder:
            Log.line("webkit: extension \(id) ships its own \(ChromeFace.folder), so it loads with no face")
            return .plain
        case .changed:
            Log.line("webkit: extension \(id)'s copy no longer holds the manifest Hush faced, so it doesn't load")
            return .refused
        case nil:
            return .plain
        }
        let face: ChromeFace.Face
        var reads = 0
        let read = { (file: String) -> Data? in
            reads += 1
            return try? Data(contentsOf: root.appending(path: file))
        }
        do { face = try ChromeFace.make(original, test: testing, pageKey: key, scoped: mark?.known, read: read) } catch {
            Log.line("webkit: extension \(id) loads with no face, since \(error == .taken ? "it ships a file where the face goes" : "its manifest is unreadable")")
            return .plain
        }
        if reads > 0 { Log.line("webkit: extension \(id)'s worker scan read \(reads) files") }
        do {
            try files.createDirectory(at: dir, withIntermediateDirectories: true)
            try? files.removeItem(at: dir.appending(path: "face.json"))
            try write(original, to: kept)
            try write(Data(face.config.utf8), to: dir.appending(path: "config.js"))
            try write(Data(source.utf8), to: dir.appending(path: "face.js"))
            try write(Data(relayPage.utf8), to: dir.appending(path: "relay.html"))
            if face.scoped { try write(Data(ChromeFace.scopeSource.utf8), to: dir.appending(path: ChromeFace.scopeName)) }
            else { try? files.removeItem(at: dir.appending(path: ChromeFace.scopeName)) }
            if let worker = face.worker { try write(Data(worker.source.utf8), to: root.appending(path: worker.path)) }
            try write(face.manifest, to: rootManifest)
        } catch {
            Log.line("FAIL webkit: extension \(id)'s face wasn't written: \((error as NSError).code)")
            // The root manifest goes last, so a copy cut off before it still loads as the build shipped it.
            return mark == nil ? .plain : .refused
        }
        return .faced(original: original, mark: face.mark)
    }

    private static func write(_ data: Data, to url: URL) throws {
        if (try? Data(contentsOf: url)) == data { return }
        try data.write(to: url, options: .atomic)
    }

    weak var owner: ProfileExtensions?
    let profile: String
    let file: URL?
    let testing: Bool
    var faces: [String: Face] = [:]
    // An update makes a new face, so the log's counts stay with the extension for the whole launch.
    var logs: [String: Logs] = [:]
    var revealed: [String: [String]] = [:]
    let settingsFile: URL?
    var settings = ExtensionSettings()
    lazy var idle = FaceIdle(testing: testing) { [weak self] in self?.lookIdle() }
    var nextSocket = 0
    private var ruleCounts: [String: (stamp: RuleStamp, count: Int)] = [:]

    init(owner: ProfileExtensions, profile: String, dir: URL?, testing: Bool) {
        self.owner = owner
        self.profile = profile
        self.testing = testing
        file = dir?.appending(path: "chrome-face.json")
        if let file, let data = try? Data(contentsOf: file) {
            revealed = (try? JSONDecoder().decode([String: [String]].self, from: data)) ?? [:]
        }
        settingsFile = dir?.appending(path: "extension-settings.json")
        // An unreadable file only loses what extensions set, which each one sets again, so it starts over.
        if let settingsFile, let data = try? Data(contentsOf: settingsFile) {
            settings = (try? JSONDecoder().decode(ExtensionSettings.self, from: data)) ?? ExtensionSettings()
        }
    }

    func adopt(_ context: WKWebExtensionContext, id: String, original: Data) {
        let kept = logs[id] ?? Logs()
        logs[id] = kept
        faces[id] = Face(id: id, context: context, original: original, revealed: Set(revealed[id] ?? []), logs: kept)
    }

    func has(_ id: String) -> Bool { faces[id] != nil }

    func missedNames(of id: String) -> [String] { logs[id]?.missed.sorted() ?? [] }

    func hidden(in id: String) -> Set<String> { faces[id]?.permissions.hidden ?? [] }

    // An off extension has no face loaded, so what the face added comes from the shipped manifest it kept, once the mark names it.
    func added(in id: String, at path: String, mark: ChromeFace.Mark?) -> Set<String> {
        if let face = faces[id] { return face.permissions.added }
        let kept = URL(fileURLWithPath: path, isDirectory: true).appending(path: ChromeFace.folder).appending(path: "manifest.json")
        guard let mark, let shipped = try? Data(contentsOf: kept), mark.names(shipped) else { return [] }
        return FacePermissions(original: shipped, revealed: []).added
    }

    // The face adds native messaging to every faced manifest, so a faced build reaches a Mac app only when it asked, and WebKit gates the rest.
    func reaches(native name: String, from id: String) -> Bool { faces[id]?.permissions.reaches(native: name) ?? true }

    // An unload closes what the extension had open and hands back its hidden views, and an uninstall also forgets what the user allowed it.
    @discardableResult
    func drop(_ id: String, forget: Bool) -> [WKWebView] {
        var closed: [WKWebView] = []
        if let face = faces.removeValue(forKey: id) {
            closed = [face.offscreen?.view, face.relay?.view].compactMap { $0 }
            face.end()
            face.offscreen?.close()
            face.relay?.end()
            for key in face.notes.keys { owner?.engine?.siteNotes.close(noteKey(id, key)) }
        }
        if forget, revealed.removeValue(forKey: id) != nil { save() }
        // Chrome reverts what a removed extension set, so the others hear the setting change back.
        if forget {
            let back = settings.remove(id)
            if back.isEmpty { saveSettings() } else { settingsChanged(back) }
        }
        lookIdle()
        return closed
    }

    func dropAll() {
        for id in Array(faces.keys) { drop(id, forget: false) }
    }

    func save() {
        guard let file, let data = try? JSONEncoder().encode(revealed) else { return }
        do { try data.write(to: file, options: .atomic) } catch {
            Log.line("FAIL webkit: the face's permissions weren't saved: \((error as NSError).code)")
        }
    }

    func answer(_ message: Any, from id: String, reply: @escaping (Any?, (any Error)?) -> Void) -> Bool {
        guard let face = faces[id] else { return false }
        guard let asked = message as? [String: Any], let op = asked["op"] as? String else {
            reply(nil, FaceError("Hush can't read that message."))
            return true
        }
        if testing { face.seen["ask " + op.prefix(30), default: 0] += 1 }
        let refuse = { (text: String) in reply(nil, FaceError(text)) }
        let note = { () -> String? in
            guard let nid = asked["id"] as? String else {
                refuse("The notification's id must be a string.")
                return nil
            }
            return nid
        }
        let needs = { (permission: String) -> Bool in
            guard face.permissions.holds(permission) else {
                refuse(face.permissions.optional.contains(permission) ? "The extension doesn't hold the \(permission) permission."
                    : "The extension's manifest doesn't ask for \(permission).")
                return false
            }
            return true
        }
        if testing, answerTest(op, asked, face: face, reply: reply, refuse: refuse) { return true }
        switch op {
        case "miss":
            if let name = asked["name"] as? String, name.count <= 80, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" }),
               !face.logs.missed.contains(name),
               face.logs.misses.say("webkit: extension \(id) reached chrome.\(name), not built",
                                    last: "webkit: extension \(id) reached \(Self.logMost) names not built, so Hush logs no more of them this launch") {
                face.logs.missed.insert(name)
            }
            reply(nil, nil)
        case "rules.left":
            // The counts come from the extension, so only a known call and whole numbers reach the log.
            if let call = asked["call"] as? String, call == "session" || call == "dynamic",
               let types = (asked["types"] as? NSNumber)?.intValue, let patterns = (asked["patterns"] as? NSNumber)?.intValue,
               types >= 0, patterns >= 0, types + patterns > 0 {
                face.logs.rules.say("webkit: extension \(id)'s \(call) rules call left out \(types) rules for requests WebKit never makes and \(patterns) with a regex WebKit can't read",
                                    last: "webkit: extension \(id) left rules out \(Self.logMost) times, so Hush logs no more of them this launch")
            }
            reply(nil, nil)
        case "rules.timed":
            let number = { (key: String) in (asked[key] as? NSNumber).map(\.intValue).flatMap { $0 >= 0 ? $0 : nil } }
            if let call = asked["call"] as? String, ["session", "dynamic", "rulesets"].contains(call),
               let added = number("added"), let removed = number("removed"), let took = number("face"), let engine = number("engine") {
                if asked["same"] as? Bool == true {
                    face.logs.same.say("webkit: extension \(id)'s \(call) rules call added \(added) and removed \(removed) and changed nothing, so the face answered it in \(took) ms",
                                       last: "webkit: extension \(id) sent \(Self.logMost) rule calls that changed nothing, so Hush logs no more of them this launch")
                } else {
                    face.logs.timed.say("webkit: extension \(id)'s \(call) rules call added \(added) and removed \(removed), the face took \(took) ms and WebKit \(engine) ms",
                                        last: "webkit: extension \(id) changed its rules \(Self.logMost) times, so Hush logs no more of them this launch")
                }
            }
            reply(nil, nil)
        case "rules.held":
            // The numbers come from the extension, so only whole numbers in range reach the log.
            if let rules = (asked["rules"] as? NSNumber)?.intValue, (1...1_000_000).contains(rules),
               let gap = (asked["gap"] as? NSNumber)?.intValue, (0...3_600_000).contains(gap) {
                let them = rules == 1 ? "it" : "them"
                face.logs.timed.say("webkit: extension \(id)'s dynamic rules call removed \(rules) rule\(rules == 1 ? "" : "s") and its next call added \(them) back unchanged \(gap) ms later, so the face answered both and WebKit kept \(them)",
                                    last: "webkit: extension \(id) changed its rules \(Self.logMost) times, so Hush logs no more of them this launch")
            }
            reply(nil, nil)
        case "busy":
            WorkerClock.keep(face.context)
            reply(WorkerClock.beat, nil)
        case "busy.cap":
            // The numbers come from the extension, so only whole numbers in range reach the log.
            if let calls = (asked["calls"] as? NSNumber)?.intValue, (1...100_000).contains(calls),
               let after = (asked["after"] as? NSNumber)?.intValue, (0...3_600_000).contains(after) {
                face.logs.late.say("webkit: extension \(id) had \(calls) call\(calls == 1 ? "" : "s") out past \(after / 1000) s, so \(calls == 1 ? "it no longer keeps" : "they no longer keep") the worker loaded",
                                   last: "webkit: extension \(id) logged \(Self.logMost) calls out too long, so Hush logs no more of them this launch")
            }
            reply(nil, nil)
        case "rules.available":
            guard let root = owner?.path(of: id) else { return refuse("Hush can't find the extension's files.") == () }
            let base = URL(fileURLWithPath: root, isDirectory: true).standardizedFileURL
            let files = StaticRules.paths(in: face.original, enabled: strings(asked["enabled"]))
                .map { base.appending(path: String($0.drop { $0 == "/" })).standardizedFileURL }
                // The paths come from the manifest, so a file outside the extension's own folder never counts.
                .filter { $0.path.hasPrefix(base.path + "/") }
            countRules(in: files) { reply(StaticRules.available(enabled: $0), nil) }
        case "fail":
            // The text comes from the extension, so only a short plain line reaches the log.
            if let what = asked["what"] as? String, what.count <= 80, what.allSatisfy({ $0.isLetter || $0 == " " }) {
                face.logs.fails.say("\(testing ? "FAIL " : "")webkit: extension \(id)'s face broke: \(what)",
                                    last: "webkit: extension \(id)'s face broke \(Self.logMost) times, so Hush logs no more of them this launch")
            }
            reply(nil, nil)
        case "notify.create":
            guard needs("notifications"), let nid = note() else { return true }
            if face.notes[nid] == nil {
                face.noteOrder.removeAll { face.notes[$0] == nil }
                // macOS keeps every banner Hush leaves up, so a build past the cap loses its oldest one, as a system removal.
                while face.notes.count >= Self.notesMost, let oldest = face.noteOrder.first {
                    face.noteOrder.removeFirst()
                    face.notes[oldest] = nil
                    owner?.engine?.siteNotes.close(noteKey(id, oldest))
                    push(id, "notifications.onClosed", [oldest, false])
                }
                face.noteOrder.append(nid)
            }
            face.notes[nid] = fields(of: asked)
            show(face, nid)
            reply(nid, nil)
        case "notify.update":
            guard needs("notifications"), let nid = note() else { return true }
            guard var note = face.notes[nid] else { return reply(false, nil) == () }
            note.merge(fields(of: asked)) { $1 }
            face.notes[nid] = note
            show(face, nid)
            reply(true, nil)
        case "notify.clear":
            guard needs("notifications"), let nid = note() else { return true }
            guard face.notes.removeValue(forKey: nid) != nil else { return reply(false, nil) == () }
            owner?.engine?.siteNotes.close(noteKey(id, nid))
            push(id, "notifications.onClosed", [nid, false])
            reply(true, nil)
        case "notify.getAll":
            guard needs("notifications") else { return true }
            reply(Dictionary(uniqueKeysWithValues: face.notes.keys.map { ($0, true) }), nil)
        case "idle.query":
            guard needs("idle") else { return true }
            let now = idle.reading()
            let threshold = IdleWatch.threshold((asked["threshold"] as? NSNumber)?.doubleValue)
            reply(IdleWatch.state(idleFor: now.idleFor, threshold: threshold, locked: now.locked).rawValue, nil)
        case "idle.interval":
            guard needs("idle") else { return true }
            face.idle.threshold = IdleWatch.threshold((asked["seconds"] as? NSNumber)?.doubleValue)
            lookIdle()
            reply(nil, nil)
        case "offscreen.create":
            guard needs("offscreen") else { return true }
            createOffscreen(face, asked["url"] as? String, reply: reply)
        case "offscreen.close":
            guard needs("offscreen") else { return true }
            guard let page = face.offscreen else { return refuse("No current offscreen document.") == () }
            face.offscreen = nil
            page.close()
            reply(nil, nil)
        case "offscreen.has":
            guard needs("offscreen") else { return true }
            reply(face.offscreen != nil, nil)
        case "contexts":
            reply(contexts(of: face), nil)
        case "perm.contains":
            reply(face.permissions.contains(strings(asked["permissions"]), granted: granted(face)), nil)
        case "perm.all":
            reply(face.permissions.all(granted: granted(face)), nil)
        case "perm.request":
            request(face, strings(asked["permissions"]), reply: reply)
        case "perm.remove":
            let rest = face.permissions.remove(strings(asked["permissions"]))
            keepRevealed(face)
            lookIdle()
            reply(rest, nil)
        case "privacy.get", "privacy.set", "privacy.clear":
            guard needs("privacy") else { return true }
            guard let name = asked["name"] as? String, ExtensionSettings.names.contains(name) else { return refuse("Hush has no such setting.") == () }
            // Chrome refuses a private window's setting to an extension not allowed there, and Hush lets none in.
            if asked["incognito"] as? Bool == true || [nil, "regular"].contains(asked["scope"] as? String) == false {
                return refuse("You do not have permission to access incognito preferences.") == ()
            }
            switch op {
            case "privacy.get":
                let now = settings.get(name, for: id)
                reply(["value": now.value, "levelOfControl": now.level.rawValue], nil)
            case "privacy.set":
                guard let value = asked["value"] as? Bool, CFGetTypeID(asked["value"] as CFTypeRef) == CFBooleanGetTypeID() else {
                    return refuse("The setting's value must be true or false.") == ()
                }
                settings.set(name, to: value, by: id)
                settingsChanged([name])
                reply(nil, nil)
            default:
                let held = settings.get(name, for: id).level == .controlled
                settings.clear(name, by: id)
                settingsChanged(held ? [name] : [])
                reply(nil, nil)
            }
        case "clip.read":
            guard needs("clipboardRead") else { return true }
            // Hush can't tell which of the extension's scripts asked, so it reads only while the extension shows a document of its own, as Chrome reads only for one.
            guard contexts(of: face).contains(where: { $0["contextType"] as? String != "BACKGROUND" }) else {
                return refuse("The clipboard is read only from an extension's own document.") == ()
            }
            reply(NSPasteboard.general.string(forType: .string) ?? "", nil)
        default:
            refuse("Hush has no \(op).")
        }
        return true
    }

    // An extension's rulesets can run to 100 MB, so the count reads them off the main thread and keeps each file's count while it stays the same.
    func countRules(in files: [URL], done: @escaping (Int) -> Void) {
        let known = ruleCounts
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var counted: [String: (stamp: RuleStamp, count: Int)] = [:]
            var total = 0
            for file in files {
                guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { continue }
                let stamp = RuleStamp(size: values.fileSize ?? -1, date: values.contentModificationDate)
                if let kept = known[file.path], kept.stamp == stamp {
                    total += kept.count
                } else if let data = try? Data(contentsOf: file, options: .alwaysMapped), let count = StaticRules.count(data) {
                    counted[file.path] = (stamp, count)
                    total += count
                }
            }
            DispatchQueue.main.async {
                self?.ruleCounts.merge(counted) { $1 }
                done(total)
            }
        }
    }

    func strings(_ value: Any?) -> [String] { (value as? [Any] ?? []).compactMap { $0 as? String } }

    func granted(_ face: Face) -> Set<String> { Set(face.context.currentPermissions.map(\.rawValue)) }

    func request(_ face: Face, _ names: [String], reply: @escaping (Any?, (any Error)?) -> Void) {
        switch face.permissions.request(names) {
        case .refuse(let why):
            reply(nil, FaceError(why))
        case .ask(let own, let rest):
            guard !own.isEmpty else { return reply(["rest": rest, "revealed": []], nil) }
            // WebKit's own request would ask a second time, so one ask covers both and Hush grants the rest itself.
            let allowed = face.permissions.optional.union(face.permissions.required)
            guard rest.allSatisfy(allowed.contains), let owner else { return reply(nil, FaceError(FacePermissions.notInManifest)) }
            let grant = { [weak self, weak face] in
                guard let self, let face, self.faces[face.id] === face else { return reply(false, nil) }
                for name in rest { face.context.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.Permission(rawValue: name)) }
                face.permissions.reveal(own)
                self.keepRevealed(face)
                self.lookIdle()
                reply(["rest": [], "revealed": own], nil)
            }
            let holding = face.permissions.required.union(face.permissions.revealed)
            guard let lines = ProfileExtensions.needsAsk(own + rest, from: face.context, holding: holding) else { return grant() }
            owner.ask(lines, in: nil, for: face.context) { yes in yes ? grant() : reply(["denied": true], nil) }
        }
    }

    func keepRevealed(_ face: Face) {
        let now = face.permissions.revealed.sorted()
        guard (revealed[face.id] ?? []) != now else { return }
        revealed[face.id] = now.isEmpty ? nil : now
        save()
    }

    // Each extension reads a setting from where it stands, so each one that may read it hears its own level of control.
    func settingsChanged(_ names: [String]) {
        guard !names.isEmpty else { return }
        saveSettings()
        for name in names {
            for face in faces.values where face.permissions.holds("privacy") {
                let now = settings.get(name, for: face.id)
                push(face.id, "privacy.\(name).onChange", [["value": now.value, "levelOfControl": now.level.rawValue]])
            }
        }
    }

    func saveSettings() {
        guard let settingsFile, let data = try? JSONEncoder().encode(settings) else { return }
        do { try data.write(to: settingsFile, options: .atomic) } catch {
            Log.line("FAIL webkit: extensions' privacy settings weren't saved: \((error as NSError).code)")
        }
    }

    // The face matches the tab by its address, since WebKit keeps its tab ids to itself.
    func historyState(_ id: String, tab: [String: Any], url: String, kind: String) {
        push(id, "webNavigation.historyState", [["tab": tab, "url": url, "kind": kind]])
    }

    // The face matches the tab by its address and place, since WebKit keeps its tab ids to itself.
    func blocked(_ id: String, tab: [String: Any], loads: [[String: String]]) {
        push(id, "webRequest.blocked", [["tab": tab, "loads": loads]])
    }

    func push(_ id: String, _ event: String, _ args: [Any]) {
        guard let face = faces[id] else { return }
        let ears = face.ports.values.filter { $0.listening.contains(event) }
        tell(face, ears, event, args)
        // As in Chrome, an event the resting worker listens to wakes it, and it hears the event once it says what it listens to again.
        guard !ears.contains(where: \.worker), face.listening.contains(event) || !face.learned else { return }
        face.queued.append((event, args, ProcessInfo.processInfo.systemUptime))
        if face.queued.count > Self.queueMost { face.queued.removeFirst(face.queued.count - Self.queueMost) }
        face.wake()
    }

    func tell(_ face: Face, _ ears: [Port], _ event: String, _ args: [Any]) {
        guard !ears.isEmpty else { return }
        if testing { face.seen["event " + event.prefix(40), default: 0] += ears.count }
        for ear in ears { ear.port.sendMessage(["event": event, "args": args]) { _ in } }
        restSoon(face)
    }

    func restSoon(_ face: Face) {
        face.rest?.cancel()
        let work = DispatchWorkItem { [weak self, weak face] in
            guard let self, let face, self.faces[face.id] === face else { return }
            face.rest = nil
            self.rest(face)
        }
        face.rest = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restAfter, execute: work)
    }

    // The worker keeps what it listens to and Hush keeps it too, so a resting worker hears its next event through a wake.
    func rest(_ face: Face) {
        for (key, ear) in face.ports where ear.worker && !face.sockets.values.contains(where: { $0.port == key }) {
            face.ports[key] = nil
            if testing { face.seen["rest", default: 0] += 1 }
            ear.port.sendMessage(["rest": true]) { _ in }
            ear.port.disconnect()
        }
    }

    func flush(_ face: Face) {
        let now = ProcessInfo.processInfo.systemUptime
        let waiting = face.queued
        face.queued = []
        // The pages heard each queued event when it came, so only the worker hears it now.
        for entry in waiting where now - entry.at < Self.queueFor {
            let ears = face.ports.values.filter { $0.worker && $0.listening.contains(entry.event) }
            if ears.isEmpty { face.queued.append(entry) } else { tell(face, ears, entry.event, entry.args) }
        }
        if face.queued.isEmpty { face.settled() }
    }

    func connect(_ port: WKWebExtension.MessagePort, from id: String) -> (any Error)? {
        guard let face = faces[id] else { return NativeHosts.Failure.missing }
        let key = ObjectIdentifier(port)
        if testing { face.seen["connect", default: 0] += 1 }
        face.ports[key] = Port(port)
        port.messageHandler = { [weak self] message, _ in
            MainActor.assumeIsolated { self?.heard(message, on: key, of: id) }
        }
        port.disconnectHandler = { [weak self] _ in
            MainActor.assumeIsolated { self?.portGone(key, of: id) }
        }
        return nil
    }

    func heard(_ message: Any?, on key: ObjectIdentifier, of id: String) {
        guard let face = faces[id], let ear = face.ports[key], let asked = message as? [String: Any], let op = asked["op"] as? String else { return }
        if testing { face.seen["port " + op.prefix(30), default: 0] += 1 }
        switch op {
        case "hello":
            ear.worker = asked["kind"] as? String == "worker"
            if ear.worker { face.answered() }
        case "listen":
            guard let event = asked["event"] as? String, event.count <= 80 else { return }
            hears(face, ear, [event])
        case "awake":
            guard ear.worker else { return }
            let events = strings(asked["events"]).filter { $0.count <= 80 }
            face.said = Set(events)
            hears(face, ear, events)
        case "unlisten":
            guard let event = asked["event"] as? String else { return }
            ear.listening.remove(event)
            if ear.worker { face.listening.remove(event) }
            if event == "idle.onStateChanged" { lookIdle() }
        case "ws.open":
            guard let sid = ChromeFace.socketID(asked["sid"]), let url = asked["url"] as? String else { return }
            open(face, sid: sid, url: url, protocols: strings(asked["protocols"]), on: key)
        case "ws.send":
            guard let sid = ChromeFace.socketID(asked["sid"]), let rid = relayID(face, key, sid) else { return }
            face.relay?.send(rid, text: asked["text"] as? String, data: asked["b64"] as? String)
        case "ws.close":
            // A close can leave its code out, so only a code that's there and breaks the socket id's rule drops the message.
            let code = asked["code"].flatMap { $0 is NSNull ? nil : $0 }
            guard let sid = ChromeFace.socketID(asked["sid"]), let rid = relayID(face, key, sid), code == nil || ChromeFace.socketID(code) != nil else { return }
            face.relay?.close(rid, code: ChromeFace.socketID(code), reason: asked["reason"] as? String)
        default:
            break
        }
        if ear.worker { restSoon(face) }
    }

    func hears(_ face: Face, _ ear: Port, _ events: [String]) {
        ear.listening.formUnion(events)
        if ear.worker {
            face.listening.formUnion(events)
            face.said?.formUnion(events)
        }
        flush(face)
        if events.contains("idle.onStateChanged") { lookIdle() }
    }

    func portGone(_ key: ObjectIdentifier, of id: String) {
        guard let face = faces[id], face.ports.removeValue(forKey: key) != nil else { return }
        for (rid, socket) in face.sockets where socket.port == key {
            face.sockets[rid] = nil
            face.relay?.close(rid, code: nil, reason: nil)
        }
        endRelayIfIdle(face)
        lookIdle()
    }

    func createOffscreen(_ face: Face, _ address: String?, reply: @escaping (Any?, (any Error)?) -> Void) {
        guard face.offscreen == nil else { return reply(nil, FaceError("Only a single offscreen document may be created.")) }
        let base = "\(ProfileExtensions.scheme)://\(face.id)/"
        guard let address, address.hasPrefix(base), let url = URL(string: address) else { return reply(nil, FaceError("Invalid URL.")) }
        guard let config = face.context.webViewConfiguration else { return reply(nil, FaceError("Hush can't make that page.")) }
        var made: FacePage?
        made = FacePage(configuration: config, url: url) { [weak face] error in
            guard let error else { return reply(nil, nil) }
            if let face, face.offscreen === made { face.offscreen = nil }
            made?.close()
            reply(nil, FaceError("The offscreen document didn't load: \(error.localizedDescription)"))
        }
        // A page whose process ended holds no document, so the extension can make it again.
        made?.onGone = { [weak face, weak made] in
            guard let face, let made, face.offscreen === made else { return }
            face.offscreen = nil
            made.close()
            Log.line("webkit: extension \(face.id)'s offscreen document ended with its process")
        }
        face.offscreen = made
    }

    func contexts(of face: Face) -> [[String: Any]] {
        let id = face.id
        let origin = "\(ProfileExtensions.scheme)://\(id)"
        func entry(_ type: String, _ named: Named, url: URL?, frame: Int) -> [String: Any] {
            var made: [String: Any] = ["contextType": type, "contextId": named.id, "tabId": -1, "windowId": -1, "frameId": frame, "incognito": false]
            if let url {
                made["documentUrl"] = url.absoluteString
                made["documentOrigin"] = origin
                made["documentId"] = named.document(at: url)
            }
            return made
        }
        var list: [[String: Any]] = []
        if let background = face.original["background"] as? [String: Any] {
            // A worker is hosted in no document, so Chrome gives it no address.
            let page = background["service_worker"] == nil ? URL(string: "\(origin)/_generated_background_page.html") : nil
            list.append(entry("BACKGROUND", face.background, url: page, frame: page == nil ? -1 : 0))
        }
        if let owner {
            if let popup = owner.popupPage(of: id) { list.append(entry("POPUP", face.name(of: popup), url: popup.url.flatMap(URL.init(string:)), frame: 0)) }
            for browser in owner.browsers {
                for page in browser.pages where page.url?.scheme == ProfileExtensions.scheme && page.url?.host() == id {
                    list.append(entry("TAB", face.name(of: page), url: page.url, frame: 0))
                }
            }
        }
        if let page = face.offscreen { list.append(entry("OFFSCREEN_DOCUMENT", face.name(of: page), url: page.url, frame: 0)) }
        return list
    }

    func lookIdle() {
        let listening = faces.values.filter { $0.permissions.holds("idle") && $0.listens("idle.onStateChanged") }
        guard !listening.isEmpty else { return idle.stop() }
        let now = idle.reading()
        var wait: Double?
        for face in listening {
            if let state = face.idle.see(idleFor: now.idleFor, locked: now.locked) { push(face.id, "idle.onStateChanged", [state.rawValue]) }
            // The unlock tells Hush itself, and nothing says the Mac turned active again, so an idle Mac is looked at again soon.
            guard !now.locked else { continue }
            let next = IdleWatch.turnsIdle(idleFor: now.idleFor, threshold: face.idle.threshold) ?? IdleWatch.shortest
            wait = min(wait ?? next, next)
        }
        idle.wait(wait)
    }
}

private struct RuleStamp: Equatable {
    let size: Int
    let date: Date?
}
