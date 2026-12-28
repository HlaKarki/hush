import AppKit
import HushCore
import ObjectiveC
import WebKit

// What hush-agent keeps on one WebKit page, like the frames it named and the stage it armed.
@MainActor
final class AgentRig: NSObject {
    fileprivate weak var page: HushPage?
    fileprivate var frames: [String: WKFrameInfo] = [:]
    fileprivate var framedCalls: [UUID: () -> Void] = [:]
    fileprivate var scriptCalls: [UUID: () -> Void] = [:]
    fileprivate var onEvent: (([String: JSON]) -> Void)?
    // A task page's scripts, kept so a view the page builds later gets them too.
    fileprivate var taskScripts: (script: String, hook: String)?
    // A lent tab's document can still hold the last agent's script, so the mark tells whether the one it has is this agent's.
    fileprivate var lentScript: (source: String, mark: String)?
    fileprivate var policy: WKPreferences.InactiveSchedulingPolicy?
    // The one armed stage, with the frame whose document holds the outlined control and the control's box in the page's CSS pixels.
    fileprivate var stage: (mark: String, frame: WKFrameInfo?, box: NSRect?)?
    // The page asks for its menu after the agent's right button goes down, so an ask before that press's mouse up is handled is the agent's.
    fileprivate var menuOwed = false
    // The user's own right click in a peeked task page opens its menu as in any tab, so an ask from that view within 1 s of the press is the user's.
    private var ownPress: TimeInterval?
    fileprivate var ownMenu: Bool {
        get { ownPress.map { ProcessInfo.processInfo.systemUptime - $0 < 1 } ?? false }
        set { ownPress = newValue ? ProcessInfo.processInfo.systemUptime : nil }
    }
    fileprivate var buttons = 0
    // Only a held move starts a drag, so an up with none since the down has nothing to wait for.
    fileprivate var dragged = false
    private var address: String?

    fileprivate static let live = NSHashTable<AgentRig>.weakObjects()

    fileprivate init(page: HushPage) {
        self.page = page
        super.init()
        Self.live.add(self)
    }

    fileprivate func dropFrames() {
        frames = [:]
        let ends = framedCalls.values
        framedCalls = [:]
        for end in ends { end() }
    }

    fileprivate func endScripts() {
        let ends = scriptCalls.values
        scriptCalls = [:]
        for end in ends { end() }
    }

    // WebKit pops a PDF's menu and a clipboard read's Paste menu past the UI delegate, so the gate asks here who opened one.
    static func refusesMenu(_ menu: NSMenu, for view: NSView?) -> Bool {
        guard let view, let window = view.window else { return false }
        let here = live.allObjects.compactMap { rig in rig.page?.web.flatMap { $0.window === window ? (rig, $0) : nil } }
        let holds = { (web: WKWebView) in view === window.contentView || view.isDescendant(of: web) }
        // The class name only picks the event's kind, so a rename costs the task its clipboard line and nothing else.
        let paste = menu.delegate.map { NSStringFromClass(type(of: $0)).contains("DOMPaste") } ?? false
        if !paste, let (rig, _) = here.first(where: { rig, web in rig.menuOwed && holds(web) }) {
            rig.menuOwed = false
            Log.line("webkit: held back a page menu an agent's press asked for")
            return true
        }
        // A task page in the main card is the user's page now, so its menu shows as a peeked page's did. Only the hidden task
        // window refuses a menu no press opened, where AppKit's tracking loop would hold the main thread.
        guard window is AgentPanel else { return false }
        // A task window's own controls have menus of their own, so only the content view, where WebKit pops a Paste menu, or a task page's view is refused.
        let tasks = here.filter { rig, web in rig.page?.onRefused != nil && holds(web) }
        guard !tasks.isEmpty else { return false }
        if !paste, let (rig, _) = tasks.first(where: { rig, web in rig.ownMenu && holds(web) }) {
            rig.ownMenu = false
            return false
        }
        refuse(menu, from: view, among: tasks, paste: paste)
        return true
    }

    private static var closed: Set<String> = []

    // A task window sits off the user's screen and AppKit's tracking loop would hold the main thread, so a menu no press there opened never shows.
    private static func refuse(_ menu: NSMenu, from view: NSView, among tasks: [(AgentRig, WKWebView)], paste: Bool) {
        let name = "\(NSStringFromClass(type(of: menu))), delegate \(menu.delegate.map { NSStringFromClass(type(of: $0)) } ?? "none")"
        // WebKit answers the page when its menu closes, so closing it unshown ends the page's wait.
        menu.delegate?.menuDidClose?(menu)
        if closed.insert(name).inserted { Log.line("webkit: closed a menu no press opened on a task window, \(name)") }
        let focused = (view.window?.firstResponder as? NSView).flatMap { responder in tasks.first { _, web in responder.isDescendant(of: web) } }
        // WebKit pops a Paste menu on the window's content view, so the page that asked is the focused one, else the one the window shows.
        let shown = tasks.first { _, web in !web.isHiddenOrHasHiddenAncestor }
        guard let (rig, web) = tasks.first(where: { _, web in view.isDescendant(of: web) }) ?? focused ?? shown, let page = rig.page else {
            return Log.line("webkit: no task page holds, has focus in or shows a closed menu, so no task heard of it")
        }
        let origin = web.url.flatMap(SiteAnswers.origin(of:)).map { $0 + "/" } ?? "this page"
        Log.line(paste ? "webkit: refused a task page's clipboard read" : "webkit: refused a menu on a task page")
        page.onRefused?(paste ? .permission(["clipboard"], origin: origin) : .menu(origin: origin))
    }

    fileprivate var lent: Bool { lentScript != nil }

    fileprivate func send(_ event: [String: JSON]) {
        guard let page else { return }
        var event = event
        event["page"] = JSON(page.agentID)
        onEvent?(event)
    }

    // A pushState or a hash change moves the page with no navigation report, so the address goes out on its own.
    func noteAddress() {
        let url = page?.url?.absoluteString
        guard url != address else { return }
        address = url
        send(["type": "url", "url": JSON(url)])
    }
}

// The worlds and the message handlers are shared, so a popup built on its opener's configuration keeps them, and each
// controller gets its scripts and handlers only once.
@MainActor
private final class AgentMessages: NSObject, WKScriptMessageHandler {
    static let shared = AgentMessages()
    static let hushWorld: WKContentWorld = {
        if #available(macOS 27.0, *) {
            let conf = WKContentWorld.Configuration()
            conf.jsHandleCreationEnabled = true
            conf.isInspectable = false
            return WKContentWorld(configuration: conf)
        }
        return .world(name: "hush")
    }()
    // Only Hush's own arm script runs here, so nothing the agent or the page sends can post an approval.
    static let stageWorld = WKContentWorld.world(name: "hush-stage")

    private let prepared = ControllerOnce()
    private let installed = NSMapTable<WKUserContentController, NSArray>.weakToStrongObjects()

    func prepare(_ view: WKWebView, script: String, hook: String) {
        let content = view.configuration.userContentController
        install([WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.hushWorld),
                 WKUserScript(source: hook, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)], in: content)
        guard prepared.first(content) else { return }
        content.add(self, contentWorld: Self.hushWorld, name: "hush")
        content.add(self, contentWorld: Self.stageWorld, name: "approved")
        content.add(self, contentWorld: .page, name: "hushConsole")
    }

    private func install(_ scripts: [WKUserScript], in content: WKUserContentController) {
        if let old = installed.object(forKey: content) as? [WKUserScript] {
            guard old.map(\.source) != scripts.map(\.source), WebKitSPI.removeUserScript.present else { return }
            for script in old { WebKitSPI.removeUserScript.send(content, script) }
        }
        for script in scripts { content.addUserScript(script) }
        installed.setObject(scripts as NSArray, forKey: content)
    }

    // The user's tab gets no user scripts and no page world hook, only the two handlers in Hush's own worlds, and a target=_blank tab shares its opener's controller, so lent pages count.
    func lend(_ view: WKWebView) {
        let content = view.configuration.userContentController
        guard !prepared.has(content), prepared.lend(content) else { return }
        content.add(self, contentWorld: Self.hushWorld, name: "hush")
        content.add(self, contentWorld: Self.stageWorld, name: "approved")
    }

    func release(_ view: WKWebView) {
        let content = view.configuration.userContentController
        guard !prepared.has(content), prepared.release(content) else { return }
        content.removeScriptMessageHandler(forName: "hush", contentWorld: Self.hushWorld)
        content.removeScriptMessageHandler(forName: "approved", contentWorld: Self.stageWorld)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let rig = (message.webView as? PageWebView)?.owner?.agentRig else { return }
        let body = message.body as? [String: Any] ?? [:]
        switch message.name {
        case "approved":
            // An unstage can fail and leave its listener behind, so only the stage armed for this ask counts.
            guard message.world === Self.stageWorld, let mark = rig.stage?.mark else { return }
            if let lost = (message.body as? [String: Any])?["lost"] as? String, lost == mark {
                rig.stage = nil
                rig.send(["type": "stage_lost"])
            } else if message.body as? String == mark {
                rig.send(["type": "approved", "main": JSON(message.frameInfo.isMainFrame)])
            }
        case "hush", "hushConsole":
            guard let type = body["type"] as? String, ["console", "pageerror"].contains(type) else { return }
            var event: [String: JSON] = ["type": JSON(type), "world": JSON(message.name == "hush" ? "hush" : "page"),
                                         "frame": JSON(message.frameInfo.request.url?.absoluteString)]
            for key in ["level", "text", "message", "stack"] {
                if let value = body[key] as? String { event[key] = JSON(String(value.prefix(4000))) }
            }
            if body["rejection"] as? Bool == true { event["rejection"] = true }
            rig.send(event)
        default:
            break
        }
    }
}

// WebKit fills a mouse event's buttons from the hardware, which an agent's press never touches, so the agent's events answer for themselves.
@MainActor
private enum AgentButtons {
    nonisolated(unsafe) static var held: Int?
    private typealias Read = @convention(c) (AnyObject, Selector) -> Int
    private static var installed = false

    static func install() {
        let selector = #selector(getter: NSEvent.pressedMouseButtons)
        guard !installed, let method = class_getClassMethod(NSEvent.self, selector) else { return }
        installed = true
        let original = unsafeBitCast(method_getImplementation(method), to: Read.self)
        // An agent's press is delivered on the main thread, so a read from any other thread still gets the hardware's answer.
        let read: @convention(block) (AnyObject) -> Int = { owner in (Thread.isMainThread ? held : nil) ?? original(owner, selector) }
        method_setImplementation(method, imp_implementationWithBlock(read))
    }
}

extension HushPage: AgentDriven {
    fileprivate var rig: AgentRig {
        if let agentRig { return agentRig }
        let made = AgentRig(page: self)
        agentRig = made
        return made
    }

    // The harness finds a task page by the id task.start names, so a page has one id for both.
    var agentID: String { "webkit-\(sessionID)" }

    var agentStaged: Bool { agentRig?.stage != nil }

    // In the host view's points, so the shell can keep its own chrome off the control.
    var agentStagedBox: NSRect? {
        guard let web, let box = agentRig?.stage?.box else { return nil }
        let top = NSRect(x: box.minX * zoom, y: box.minY * zoom, width: box.width * zoom, height: box.height * zoom)
        return web.convert(web.isFlipped ? top : NSRect(x: top.minX, y: web.bounds.height - top.maxY, width: top.width, height: top.height), to: hostView)
    }

    func agentUnstage() { Task { await unstage() } }

    var agentStagedFrame: URL? {
        guard let frame = agentRig?.stage?.frame, !frame.isMainFrame else { return nil }
        let origin = frame.securityOrigin
        return FrameSite.origin(protocol: origin.protocol, host: origin.host, port: origin.port, scheme: frame.request.url?.scheme)
    }

    var onAgentEvent: (([String: JSON]) -> Void)? {
        get { agentRig?.onEvent }
        set { rig.onEvent = newValue }
    }

    func agentPrepare(script: String, hook: String) {
        _ = WebKitSPI.beforeUnloadPanel
        let rig = rig
        let replaces = rig.taskScripts.map { $0.script != script } ?? false
        rig.taskScripts = (script, hook)
        report(to: rig)
        guard let web else { return }
        attach(rig, to: web)
        // hush-agent's script does nothing in a document that has one, so another agent's leaves first.
        if replaces { web.runQuietly("\(PageDOM.own("__hushOff"))?.()", in: nil, in: AgentMessages.hushWorld) }
        // The user scripts reach the next document, so the one already showing gets them now.
        web.runQuietly(script, in: nil, in: AgentMessages.hushWorld)
        web.runQuietly(hook, in: nil, in: .page)
    }

    // A sleep drops the page's web view and a wake builds a new one, so the rig's handlers, scripts and view hooks go onto
    // whichever view the page holds and leave with it.
    func agentAttach(_ view: WKWebView) {
        if let rig = agentRig { attach(rig, to: view) }
    }

    func agentDetach(_ view: WKWebView) {
        if let rig = agentRig { detach(rig, from: view) }
    }

    private func attach(_ rig: AgentRig, to view: WKWebView) {
        (view as? PageWebView)?.onRefusedDrag = { [weak rig] in rig?.send(["type": "drag_refused"]) }
        (view as? PageWebView)?.onOwnMenuPress = { [weak rig] in
            rig?.menuOwed = false
            rig?.ownMenu = true
        }
        network.watch(view, send: { [weak rig] in rig?.send($0) }, listening: { [weak rig] in rig?.onEvent != nil })
        let preferences = view.configuration.preferences
        if let scripts = rig.taskScripts {
            // An agent page sits in a window nobody looks at, and WebKit would suspend it there.
            preferences.inactiveSchedulingPolicy = .none
            PageOcclusion.settle(view, testing: profile.testing, driven: true)
            // WebKit drops a window.open no click started and tells nobody, so a task page's all reach Hush, which turns those down itself.
            if WebKitSPI.userInitiated.present { preferences.javaScriptCanOpenWindowsAutomatically = true }
            (view as? PageWebView)?.reachesHidden = true
            AgentMessages.shared.prepare(view, script: scripts.script, hook: scripts.hook)
        } else if rig.lent {
            // The user can switch away mid-read, and WebKit suspends a page that left its window.
            rig.policy = preferences.inactiveSchedulingPolicy
            preferences.inactiveSchedulingPolicy = .none
            // The user can cover the window while Claude works in the tab, and a covered page would stop drawing under Claude's steps.
            PageOcclusion.settle(view, testing: profile.testing, driven: true)
            AgentMessages.shared.lend(view)
        }
    }

    // Frames, handles and a stage name documents of the view that goes, so they go with it.
    private func detach(_ rig: AgentRig, from view: WKWebView) {
        (view as? PageWebView)?.onRefusedDrag = nil
        (view as? PageWebView)?.onOwnMenuPress = nil
        (view as? PageWebView)?.reachesHidden = false
        network.unwatch(view)
        rig.dropFrames()
        rig.stage = nil
        rig.buttons = 0
        guard rig.lent else { return }
        AgentMessages.shared.release(view)
        if let policy = rig.policy { view.configuration.preferences.inactiveSchedulingPolicy = policy }
        rig.policy = nil
        PageOcclusion.settle(view, testing: profile.testing, driven: false)
    }

    // A driven page never sleeps, so a call finds no view only on a page that closed or a tab still waking for its first read.
    private var liveView: WKWebView {
        get throws {
            guard let web else { throw ControlFailure("no_page", "\(agentID) has no page to drive right now, since it closed or its tab is asleep") }
            return web
        }
    }

    private func report(to rig: AgentRig) {
        onNavigation = { [weak rig] phase, error in
            guard let rig, let page = rig.page else { return }
            if phase == "commit" { rig.dropFrames() }
            var event: [String: JSON] = ["type": "nav", "phase": JSON(phase), "url": JSON(page.url?.absoluteString), "main": true]
            if let error = error as NSError? {
                event["domain"] = JSON(error.domain)
                event["code"] = JSON(error.code)
                // WebKit calls a load that became a download interrupted, so the agent hears what Playwright says for one.
                event["text"] = JSON(HushPage.becameDownload(error) ? "Download is starting" : error.localizedDescription)
            }
            if phase == "finish" { event["title"] = JSON(page.title) }
            rig.send(event)
        }
    }

    // The page stays in the user's window, so it gets none of a task page's panel setup.
    func agentLend(script: String) {
        let rig = rig
        guard rig.lentScript?.source != script else { return }
        let driven = rig.lent
        rig.lentScript = (script, UUID().uuidString)
        if driven { return }
        report(to: rig)
        if let web { attach(rig, to: web) }
    }

    func agentEndScripts() { agentRig?.endScripts() }

    func agentRelease() async {
        guard let rig = agentRig, rig.lent else { return }
        rig.endScripts()
        agentRig = nil
        onNavigation = nil
        if let web { detach(rig, from: web) }
        guard !closing else { return }
        // WebKit runs no script while a dialog holds the page, so the sweep waits for the user's answer.
        if holdsDialog {
            afterDialog.append { [weak self] in Task { await self?.sweep() } }
            return
        }
        await sweep()
    }

    // A new lend that came during the sweep put its own script in, so the sweep stops short of it.
    private func sweep() async {
        guard agentRig == nil, !closing else { return }
        for frame in await allFrames(upTo: .max) {
            guard agentRig == nil, let web else { return }
            _ = try? await call("\(PageDOM.own("hushUnstage"))?.(); return true", [:], frame: frame, world: AgentMessages.stageWorld, timeout: 3)
            web.runQuietly(Self.stageSweep, in: frame, in: .defaultClient)
            _ = try? await call("\(PageDOM.own("__hushOff"))?.(); return true", [:], frame: frame, world: AgentMessages.hushWorld, timeout: 3)
        }
    }

    // The agent's outline is an inline style on the user's page, so it would stay if the agent is cut before it takes it off.
    func clearStage() {
        guard let web else { return }
        web.runQuietly(Self.stageSweep, in: nil, in: .defaultClient)
        if let frame = agentRig?.stage?.frame { web.runQuietly(Self.stageSweep, in: frame, in: .defaultClient) }
    }

    // A control or a frame can sit in an open shadow root, which a selector on the document never reaches, so this walks into each one.
    private static let marks = """
        \(PageDOM.script)
        const marks = (root, selector) => {
          const found = [...dom.call(root, "querySelectorAll", selector)];
          for (const el of dom.call(root, "querySelectorAll", "*")) {
            const shadow = dom.get(el, "shadowRoot");
            if (shadow) found.push(...marks(shadow, selector));
          }
          return found;
        };
        """

    private static let stageSweep = """
        (() => {
          \(marks)
          for (const el of marks(document, "[data-hush-stage]")) {
            const style = dom.get(el, "style");
            style.removeProperty("outline");
            style.removeProperty("outline-offset");
            if (!dom.call(el, "getAttribute", "style")) dom.call(el, "removeAttribute", "style");
            dom.call(el, "removeAttribute", "data-hush-stage");
          }
          return true;
        })()
        """

    private static let leftBody = """
        \(marks)
        const listen = EventTarget.prototype.addEventListener;
        return { url: location.href, hush: typeof \(PageDOM.own("__hush")), input: typeof \(PageDOM.own("__hushInput")),
                 listen: typeof \(PageDOM.own("__hushListen")), off: typeof \(PageDOM.own("__hushOff")),
                 marked: marks(document, "[data-hush-stage]").length,
                 handler: typeof window.webkit?.messageHandlers?.hush, approved: typeof window.webkit?.messageHandlers?.approved,
                 nativeListen: /\\[native code\\]/.test(Function.prototype.toString.call(listen)),
                 nativeObserver: /\\[native code\\]/.test(Function.prototype.toString.call(MutationObserver)) };
        """

    func agentLeftovers() async -> JSON {
        func read(_ value: Any?) -> JSON { do { return try ControlCodec.answer(value) } catch { return JSON(error.code) } }
        let frames = await eachFrame(Self.leftBody).map { read($0) }
        let stage = try? await call("return { unstage: typeof \(PageDOM.own("hushUnstage")), approved: typeof window.webkit?.messageHandlers?.approved }",
                                    [:], frame: nil, world: AgentMessages.stageWorld, timeout: 3)
        let page = try? await call("""
            \(Self.marks)
            return { hooked: typeof \(PageDOM.own("__hushHooked")), console: typeof window.webkit?.messageHandlers?.hushConsole,
                     marked: marks(document, "[data-hush-stage]").length }
            """, [:], frame: nil, world: .page, timeout: 3)
        return ["rig": JSON(agentRig != nil), "navigation": JSON(onNavigation != nil), "network": JSON(web.map(PageNetwork.watched) ?? false), "occlusion": web.flatMap(PageOcclusion.detects).map { JSON($0) } ?? .null, "frames": .array(frames),
                "stage": read(stage), "page": read(page),
                "userScripts": web.map { JSON($0.configuration.userContentController.userScripts.count) } ?? .null,
                "policy": web.map { JSON($0.configuration.preferences.inactiveSchedulingPolicy.rawValue) } ?? .null,
                "fraudWarning": web.map { JSON($0.configuration.preferences.isFraudulentWebsiteWarningEnabled) } ?? .null]
    }

    func agentBlocked(_ url: URL) {
        rig.send(["type": "nav", "phase": "blocked", "url": JSON(url.absoluteString), "main": true])
    }

    func agent(_ verb: String, _ args: [String: JSON], shots: URL) async throws -> JSON {
        // WebKit runs no script, shot or input on a page whose dialog is open, so a new call would wait forever.
        if holdsDialog, ["js", "frames", "input", "shot", "fields"].contains(verb) {
            if agentRig?.lent == true || isUsers {
                throw ControlFailure("lent_dialog", "the user has a dialog open on this \(isUsers ? "page" : "tab") and it's the user's to answer, so nothing ran. Read the \(isUsers ? "page" : "tab") again in a moment, or tell the user in chat")
            }
            throw ControlFailure("dialog_open", "a dialog is open on \(agentID), so answer it first")
        }
        guard agentRig?.lent == true, let view = web as? PageWebView else { return try await agentVerb(verb, args, shots: shots) }
        // The page asks for the window's focus a moment after a script focuses a field, so the hold lasts a turn past the call.
        view.agentCalls += 1
        defer { DispatchQueue.main.async { view.agentCalls -= 1 } }
        return try await agentVerb(verb, args, shots: shots)
    }

    private func agentVerb(_ verb: String, _ args: [String: JSON], shots: URL) async throws -> JSON {
        switch verb {
        case "js": return try await runScript(args)
        case "frames": return try await listFrames(args)
        case "input": return try await input(args)
        case "shot": return try await shot(args, folder: shots)
        case "fields": return try await fields()
        case "stage": return try await stage(args)
        case "state":
            return ["url": JSON(url?.absoluteString), "title": JSON(title), "loading": JSON(isLoading), "failed": network.report()]
        case "load":
            guard let target = args["url"]?.string.flatMap(URL.init(string:)) else { throw ControlFailure("bad_args", "args.url must be a URL") }
            try AllowList.refuseFile(target)
            load(target)
            return [:]
        case "go":
            switch args["to"]?.string {
            case "back": return ["moved": JSON(await step(-1))]
            case "forward": return ["moved": JSON(await step(1))]
            case "reload": reload()
            default: throw ControlFailure("bad_args", "args.to must be back, forward or reload")
            }
            return ["moved": true]
        case "close":
            close()
            return [:]
        default:
            throw ControlFailure("bad_verb", "no wk verb \(verb)")
        }
    }

    // WebKit's list and goBack skip an entry a page left by a script with no click, while CDP steps onto it, so the agent steps the page's own history.
    private func step(_ by: Int) async -> Bool {
        guard let web else { return false }
        let rig = rig
        let list = web.backForwardList
        let near = by < 0 ? backHistory.first : forwardHistory.first
        let read = (try? await call("const n = globalThis.navigation, at = n?.currentEntry?.index ?? -1; return [history.length, at < 0 ? null : n.entries()[at + by]?.url ?? null]",
                                    ["by": by], frame: nil, world: AgentMessages.hushWorld, timeout: 1)) as? [Any]
        guard stillDrives(rig) else { return false }
        let count = (read?.first as? NSNumber)?.intValue ?? 0
        // The Navigation API lists only the page's own origin, so a neighbor it can't see may be another site.
        let neighbor = (read?.last as? String).flatMap(URL.init(string:))
        guard count > list.backList.count + 1 + list.forwardList.count, neighbor != nil || near != nil else {
            guard let near else { return false }
            go(to: near)
            return true
        }
        leaveFirst(for: neighbor, unknown: neighbor == nil) { [weak self] in
            self?.web?.callQuietly("history.go(by)", arguments: ["by": by], in: nil, in: AgentMessages.hushWorld)
        }
        return true
    }

    // MARK: Script

    private func world(_ name: String?) throws -> WKContentWorld {
        switch name {
        case nil, "hush": return AgentMessages.hushWorld
        case "page": return .page
        default: throw ControlFailure("bad_args", "args.world must be hush or page")
        }
    }

    private func frame(_ args: [String: JSON]) throws -> WKFrameInfo? {
        guard let name = args["frame"]?.string else { return nil }
        guard let found = rig.frames[name] else { throw ControlFailure("no_frame", "no frame \(name) on \(agentID)") }
        return found
    }

    // WebKit hands undefined back as a nil inside Any, so it gets unwrapped or it reads as the string "nil".
    private static func unwrapped(_ value: Any) -> Any? {
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional else { return value }
        guard let inner = mirror.children.first else { return nil }
        return unwrapped(inner.value)
    }

    // Playwright's evaluate runs as a click on Chromium, so only the agent's own script call does here and Hush's reads leave the page's activation alone.
    private func call(_ body: String, _ arguments: [String: Any], frame: WKFrameInfo?, world: WKContentWorld,
                      timeout: TimeInterval?, gesture: Bool = false) async throws -> Any? {
        let web = try liveView
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<Any?, Error>) in
            let once = AnswerOnce(resuming: done)
            let id = UUID()
            // WebKit can leave a call in a frame unanswered once its page moves on, so the page's commit ends it.
            if frame?.isMainFrame == false {
                agentRig?.framedCalls[id] = { once.answer(.failure(ControlFailure("js", "the frame went with its page, which loaded another document"))) }
            }
            // WebKit can't cancel a call, so its promise stays in the page and only the wait for it ends.
            if gesture {
                agentRig?.scriptCalls[id] = { once.answer(.failure(ControlFailure("js", "the page went to someone else before the script ended"))) }
            }
            let answer: (Result<Any, Error>) -> Void = { [weak self] result in
                self?.agentRig?.framedCalls[id] = nil
                self?.agentRig?.scriptCalls[id] = nil
                switch result {
                case .success(let value): once.answer(.success(Self.unwrapped(value)))
                case .failure(let error):
                    let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
                    once.answer(.failure(ControlFailure("js", message)))
                }
            }
            if gesture {
                web.callAsyncJavaScript(body, arguments: arguments, in: frame, in: world) { answer($0) }
            } else {
                web.callQuietly(body, arguments: arguments, in: frame, in: world, then: answer)
            }
            if let timeout {
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    self?.agentRig?.framedCalls[id] = nil
                    self?.agentRig?.scriptCalls[id] = nil
                    once.answer(.failure(ControlFailure("timeout", "the script ran over \(Int(timeout * 1000)) ms")))
                }
            }
        }
    }

    private static let missing = "__hush_missing_9c41"
    private static let wentAway = ControlFailure("js", "the page went to someone else before this call ended, so the rest of it didn't run")

    // The user can take a lent tab back during an await, so whatever runs in the page after one asks this first.
    private func stillDrives(_ rig: AgentRig) -> Bool { agentRig === rig && (lent || !rig.lent) }

    private func runScript(_ args: [String: JSON]) async throws -> JSON {
        let body: String = try args.required("body")
        let arguments = args["args"]?.objectValue?.mapValues(\.foundation) ?? [:]
        let frame = try frame(args), world = try world(args["world"]?.string)
        let value = try await lentCall(body, arguments, frame: frame, world: world, timeout: args["timeout_ms"]?.number.map { $0 / 1000 }, gesture: true)
        return try ControlCodec.answer(value) { other in
            if #available(macOS 27.0, *), other is WKJSHandle { return "<handle>" }
            return nil
        }
    }

    // Evaluating the 300 KB script costs more than a call, so a lent document gets it only when a call finds it missing.
    private func lentCall(_ body: String, _ arguments: [String: Any], frame: WKFrameInfo?, world: WKContentWorld,
                          timeout: TimeInterval?, gesture: Bool = false) async throws -> Any? {
        guard let rig = agentRig, let script = rig.lentScript, world === AgentMessages.hushWorld else {
            return try await call(body, arguments, frame: frame, world: world, timeout: timeout, gesture: gesture)
        }
        let value = try await call("if (\(PageDOM.own("__hush"))?.mark !== \"\(script.mark)\") return \"\(Self.missing)\";\n" + body, arguments, frame: frame, world: world, timeout: timeout, gesture: gesture)
        guard value as? String == Self.missing else { return value }
        guard stillDrives(rig) else { throw Self.wentAway }
        let own = PageDOM.own("__hush")
        try await inject("\(PageDOM.own("__hushOff"))?.();\n\(script.source)\nif (\(own)) \(own).mark = \"\(script.mark)\";", frame: frame)
        guard stillDrives(rig), rig.lentScript?.mark == script.mark else { throw Self.wentAway }
        return try await call(body, arguments, frame: frame, world: world, timeout: timeout, gesture: gesture)
    }

    private func inject(_ script: String, frame: WKFrameInfo?) async throws {
        let web = try liveView
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let once = AnswerOnce(resuming: done)
            web.runQuietly(script + "\ntrue", in: frame, in: AgentMessages.hushWorld) { result in
                if case .failure(let error) = result { return once.answer(.failure(ControlFailure("js", error.localizedDescription))) }
                once.answer(.success(()))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { once.answer(.failure(ControlFailure("timeout", "the page took over 10 s to take hush-agent's script"))) }
        }
    }

    // MARK: Frames

    // A WKJSHandle of an iframe's window names that frame's WKFrameInfo, so a frame is found from its element with no
    // message the page could see.
    private func listFrames(_ args: [String: JSON]) async throws -> JSON {
        guard #available(macOS 27.0, *) else { throw ControlFailure("not_on_engine", "frames need macOS 27's WKJSHandle") }
        let body = args["body"]?.string
            ?? "return [...Document.prototype.querySelectorAll.call(document, 'iframe, frame')].map(f => window.webkit.createJSHandle(f.contentWindow))"
        let arguments = args["args"]?.objectValue?.mapValues(\.foundation) ?? [:]
        // A nested frame's parent may never have run a call of its own, so on a lent tab its script can still be missing.
        let value = try await lentCall(body, arguments, frame: try frame(["frame": args["parent"] ?? .null]), world: AgentMessages.hushWorld, timeout: 10)
        let handles = (value as? [Any] ?? []).compactMap { $0 as? WKJSHandle }
        let names = args["names"]?.array?.compactMap(\.string)
        var listed: [JSON] = []
        for (n, handle) in handles.enumerated() {
            let info = await Self.frameInfo(handle)
            let name = names.flatMap { n < $0.count ? $0[n] : nil } ?? "f\(rig.frames.count + 1)"
            if let info { rig.frames[name] = info }
            listed.append(["name": JSON(name), "url": JSON(info?.request.url?.absoluteString), "main": info.map { JSON($0.isMainFrame) } ?? .null,
                           "origin": JSON(info.map(Self.origin))])
        }
        return .array(listed)
    }

    private static func origin(_ info: WKFrameInfo) -> String {
        let origin = info.securityOrigin
        return "\(origin.protocol)://\(origin.host)\(origin.port > 0 ? ":\(origin.port)" : "")"
    }

    @available(macOS 27.0, *)
    private static func frameInfo(_ handle: WKJSHandle) async -> WKFrameInfo? {
        await withCheckedContinuation { done in handle.getWindowProxyFrame { done.resume(returning: $0) } }
    }

    // WebKit's own scroll command moves the box the page last had a press in, so a box nobody pressed yet has to be found first.
    // The points are in the page's view from its top left, and the first one over something that can still move that way wins.
    func scroll(_ way: PageScroll, at points: [CGPoint]) {
        Task {
            for point in points where await scrollBox(way, at: point) { return }
            scroll(way)
        }
    }

    // It goes down through the frames under the point, then back out, so a frame that is at its end hands the key to what holds it.
    private func scrollBox(_ way: PageScroll, at point: CGPoint) async -> Bool {
        let zoom = max(zoom, 0.01), off = shownOffset
        var path: [(frame: WKFrameInfo?, x: Double, y: Double)] = [(nil, (point.x + off.x) / zoom, (point.y + off.y) / zoom)]
        var entering = true
        while let here = path.last {
            let arguments: [String: Any] = ["way": way.rawValue, "x": here.x, "y": here.y, "enter": entering && path.count < 6]
            let answer = try? await call(Self.scrollBody, arguments, frame: here.frame, world: AgentMessages.hushWorld, timeout: 1)
            let found = answer as? [String: Any] ?? [:]
            if found["moved"] != nil { return true }
            if #available(macOS 27.0, *), let handle = found["frame"] as? WKJSHandle, let inner = await Self.frameInfo(handle),
               let x = found["x"] as? Double, let y = found["y"] as? Double {
                path.append((inner, x, y))
            } else {
                path.removeLast()
                entering = false
            }
        }
        return false
    }

    private static let scrollBody = """
        \(PageDOM.script)
        const down = /Down|End/.test(way), line = /Line/.test(way);
        const flow = el => getComputedStyle(el).overflowY;
        const html = dom.get(document, "documentElement"), page = dom.get(document, "scrollingElement"), body = dom.get(document, "body");
        // A body hands its overflow to the window while html sets none, so its own box never moves then.
        const view = body && flow(html) === "visible" ? body : html;
        const rolls = el => el === page ? !/hidden|clip/.test(flow(view)) : el !== view && el !== html && /auto|scroll/.test(flow(el));
        let el = dom.call(document, "elementFromPoint", x, y);
        for (let shadow, inner; (shadow = dom.get(el, "shadowRoot")) && (inner = dom.call(shadow, "elementFromPoint", x, y)) && inner !== el;) el = inner;
        const framed = dom.get(el, "contentWindow");
        if (enter && framed && window.webkit?.createJSHandle) {
          const box = dom.call(el, "getBoundingClientRect");
          return { frame: window.webkit.createJSHandle(framed), x: x - box.x - el.clientLeft, y: y - box.y - el.clientTop };
        }
        for (; el; el = dom.get(el, "assignedSlot") ?? dom.get(el, "parentElement") ?? dom.get(dom.call(el, "getRootNode"), "host")) {
          if (!rolls(el)) continue;
          const room = dom.get(el, "clientHeight"), tall = dom.get(el, "scrollHeight"), span = tall - room, style = getComputedStyle(el);
          // A reversed column, as chats use, counts up from its end in negative numbers.
          const base = style.display.endsWith("flex") && style.flexDirection === "column-reverse" ? span : 0;
          // A new scroll stops one that still moves, so a step pressed then goes on from where that one was going.
          const last = \(PageDOM.own("hushScroll")), going = last?.el === el && performance.now() < last.until;
          const from = (going ? last.top : dom.get(el, "scrollTop")) + base;
          if (down ? from > span - 1 : from < 1) continue;
          const step = line ? 40 : /Page/.test(way) ? Math.max(room * 0.8, room - 40) : tall;
          const top = Math.max(0, Math.min(span, from + (down ? step : -step))) - base;
          const smooth = going || !line;
          if (smooth) {
            globalThis.hushScroll = { el, top, until: performance.now() + 500 };
            const stop = \(PageDOM.own("hushScrolled")) ?? (() => { delete globalThis.hushScroll; });
            globalThis.hushScrolled = stop;
            addEventListener("wheel", stop, { capture: true, passive: true });
          }
          dom.call(el, "scrollTo", { top, behavior: smooth ? "smooth" : "instant" });
          return { moved: true };
        }
        return {};
        """

    // What the body answers in each frame, the main one first, and nil for a frame that gave no answer.
    private func eachFrame(_ body: String) async -> [Any?] {
        var answers: [Any?] = []
        for frame in await allFrames() {
            answers.append(try? await call(body, [:], frame: frame, world: AgentMessages.hushWorld, timeout: 3))
        }
        return answers
    }

    // Every frame, the main one first, so the password masking sees fields inside iframes too. It reads them at each step, so it stops at 40.
    private func allFrames(upTo most: Int = 40) async -> [WKFrameInfo?] {
        guard #available(macOS 27.0, *) else { return [nil] }
        var found: [WKFrameInfo?] = [nil]
        var next = 0
        let body = Self.marks + "\nreturn marks(document, 'iframe, frame, object').map(f => f.contentWindow && window.webkit.createJSHandle(f.contentWindow)).filter(Boolean)"
        while next < found.count, found.count < most {
            let parent = found[next]
            next += 1
            guard let value = try? await call(body, [:], frame: parent, world: AgentMessages.hushWorld, timeout: 3) else { continue }
            for handle in (value as? [Any] ?? []).compactMap({ $0 as? WKJSHandle }) {
                if let info = await Self.frameInfo(handle) { found.append(info) }
            }
        }
        return found
    }

    private static let fieldsBody = """
        \(marks)
        const values = [];
        let filled = false;
        for (const input of marks(document, "input")) {
          const password = input.type === "password";
          if (!password && !/\\b(current|new)-password\\b/i.test(input.autocomplete)) continue;
          if (input.value) values.push(input.value);
          try { if (password && input.matches(":autofill")) filled = true; } catch {}
        }
        return { values, filled };
        """

    private func fields() async throws -> JSON {
        var values: [JSON] = []
        var filled = false
        for case let found as [String: Any] in await eachFrame(Self.fieldsBody) {
            values += (found["values"] as? [String] ?? []).map { JSON($0) }
            if found["filled"] as? Bool == true { filled = true }
        }
        return ["values": .array(values), "filled": JSON(filled)]
    }

    // MARK: Approve

    private static let armBody = """
        \(marks)
        const el = marks(document, '[data-hush-stage="' + CSS.escape(mark) + '"]')[0];
        if (!el) return false;
        const style = dom.get(el, "style");
        const before = ["outline", "outline-offset"].map(name => [name, style.getPropertyValue(name), style.getPropertyPriority(name)]);
        style.setProperty("outline", "3px solid #ff8a00", "important");
        // A control that fills its frame or a clipping card would lose an outline drawn outside it, so that one goes inside unless it's too small to show one there.
        const box = dom.call(el, "getBoundingClientRect"), view = dom.get(document, "documentElement"), body = dom.get(document, "body");
        let room = Math.min(box.left, box.top, view.clientWidth - box.right, view.clientHeight - box.bottom);
        const above = node => dom.get(node, "parentElement") ?? dom.get(dom.get(node, "parentNode"), "host");
        for (let up = above(el); up && up !== body && up !== view; up = above(up)) {
          const css = getComputedStyle(up);
          if (css.overflowX === "visible" && css.overflowY === "visible") continue;
          const clip = dom.call(up, "getBoundingClientRect"), left = clip.left + dom.get(up, "clientLeft"), top = clip.top + dom.get(up, "clientTop");
          room = Math.min(room, box.left - left, box.top - top, left + dom.get(up, "clientWidth") - box.right, top + dom.get(up, "clientHeight") - box.bottom);
          break;
        }
        style.setProperty("outline-offset", room < 5 && Math.min(box.width, box.height) >= 12 ? "-5px" : "2px", "important");
        const listener = event => {
          if (event.isTrusted && event.composedPath().includes(el)) window.webkit.messageHandlers.approved.postMessage(mark);
        };
        // A page that leaves can come back from the back-forward cache, so the stage comes off before Hush hears it's lost.
        const lost = () => {
          \(PageDOM.own("hushUnstage"))?.();
          window.webkit.messageHandlers.approved.postMessage({ lost: mark });
        };
        window.addEventListener("click", listener, true);
        window.addEventListener("pagehide", lost);
        globalThis.hushStaged = mark;
        globalThis.hushUnstage = () => {
          window.removeEventListener("click", listener, true);
          window.removeEventListener("pagehide", lost);
          for (const [name, value, priority] of before) style.setProperty(name, value, priority);
          if (!dom.call(el, "getAttribute", "style")) dom.call(el, "removeAttribute", "style");
          dom.call(el, "removeAttribute", "data-hush-stage");
          delete globalThis.hushUnstage;
          delete globalThis.hushStaged;
        };
        // A test holds the arm here with its loss listener on, so the page can leave while the call is in flight.
        if (hold) await new Promise(done => setTimeout(done, hold));
        return true;
        """

    // A page script can't make a trusted click and a click never leaves its document, so the stage arms in the control's own frame.
    private func stage(_ args: [String: JSON]) async throws -> JSON {
        let world = AgentMessages.stageWorld
        let rig = rig
        if args["check"]?.bool == true {
            guard let staged = rig.stage else { return ["armed": false] }
            let value = try? await call("return \(PageDOM.own("hushStaged"))", [:], frame: staged.frame, world: world, timeout: 3)
            return ["armed": JSON(value as? String == staged.mark)]
        }
        if args["gone"]?.bool == true {
            if left(args) { return ["gone": true] }
            return ["gone": JSON(await gone(try frame(args)))]
        }
        await unstage()
        if args["off"]?.bool == true { return ["armed": false] }
        let mark = try args.required("mark")
        if StageHold.seconds > 0, !StageHold.lookup, !StageHold.inside {
            Log.line("stage: a test holds the arm \(StageHold.seconds) s")
            try? await Task.sleep(for: .seconds(StageHold.seconds))
        }
        let hold = StageHold.inside ? StageHold.seconds * 1000 : 0
        if hold > 0 { Log.line("stage: a test holds the arm inside its call \(StageHold.seconds) s") }
        guard stillDrives(rig) else { throw Self.wentAway }
        if left(args) { return ["armed": false, "lost": true] }
        let frame = try frame(args)
        // A frame that goes in the arm's own turn posts its loss before the arm answers, so the stage is held from the start to hear it.
        rig.stage = (mark, frame, box(args))
        let value: Any?
        do { value = try await call(Self.armBody, ["mark": mark, "hold": hold], frame: frame, world: world, timeout: 3) } catch {
            let held = rig.stage?.mark == mark
            if held { rig.stage = nil }
            // A frame removed mid-call fails the call and a document that leaves mid-call never answers it, so the loss answers in place of either error.
            if !held { return ["armed": false, "lost": true] }
            if await gone(frame) { return ["armed": false, "lost": true] }
            throw error
        }
        guard rig.stage?.mark == mark else { return ["armed": false, "lost": true] }
        // A mark the arm can't find went with its control or sits where the arm can't reach, and only the agent's ref can tell which.
        guard value as? Bool == true else {
            rig.stage = nil
            return ["armed": false]
        }
        return ["armed": true]
    }

    // An agent older than this Hush sends no box.
    private func box(_ args: [String: JSON]) -> NSRect? {
        guard let box = args["box"], let x = box["x"]?.number, let y = box["y"]?.number,
              let width = box["width"]?.number, let height = box["height"]?.number else { return nil }
        return NSRect(x: x, y: y, width: width, height: height)
    }

    // A main frame commit clears the frame names, so a name the page no longer holds is a frame that went with its document.
    private func left(_ args: [String: JSON]) -> Bool {
        guard let name = args["frame"]?.string else { return false }
        return rig.frames[name] == nil
    }

    // Nothing in a frame that left before the arm can post its loss, so the page and then WebKit say whether the control is gone.
    private func gone(_ frame: WKFrameInfo?) async -> Bool {
        guard let web else { return true }
        guard let frame else { return false }
        return await withCheckedContinuation { done in
            web.runQuietly("true", in: frame, in: AgentMessages.stageWorld) { result in
                guard case .failure(let error) = result else { return done.resume(returning: false) }
                let failure = error as NSError
                done.resume(returning: failure.domain == WKError.errorDomain && failure.code == WKError.javaScriptInvalidFrameTarget.rawValue)
            }
        }
    }

    private func unstage() async {
        guard let staged = agentRig?.stage else { return }
        agentRig?.stage = nil
        _ = try? await call("\(PageDOM.own("hushUnstage"))?.(); return true", [:], frame: staged.frame, world: AgentMessages.stageWorld, timeout: 3)
    }

    // MARK: Input

    // Points come in CSS pixels from the view's top left, the frame a page's getBoundingClientRect uses, and a CSS pixel is `zoom` view points.
    private func windowPoint(_ args: [String: JSON], in web: WKWebView) -> NSPoint {
        let x = (args["x"]?.number ?? 0) * zoom, y = (args["y"]?.number ?? 0) * zoom
        let point = web.isFlipped ? NSPoint(x: x, y: y) : NSPoint(x: x, y: web.bounds.height - y)
        return web.convert(point, to: nil)
    }

    private static func flags(_ args: [String: JSON]) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        for name in args["mods"]?.array?.compactMap(\.string) ?? [] {
            switch name {
            case "cmd": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "opt": flags.insert(.option)
            case "ctrl": flags.insert(.control)
            default: break
            }
        }
        return flags
    }

    private func mouseEvent(_ type: NSEvent.EventType, _ args: [String: JSON], clicks: Int) throws -> NSEvent {
        let web = try liveView
        guard let event = NSEvent.mouseEvent(with: type, location: windowPoint(args, in: web), modifierFlags: Self.flags(args),
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: web.window?.windowNumber ?? 0,
                                             context: nil, eventNumber: 0, clickCount: type == .mouseMoved ? 0 : clicks,
                                             pressure: [.leftMouseDown, .leftMouseDragged].contains(type) ? 1 : 0) else {
            throw ControlFailure("input_failed", "NSEvent refused a \(type) event")
        }
        return event
    }

    // A prohibited app's window drops mouse events in sendEvent, and the peek's panel would take the agent's own input
    // for the user's, so every event goes straight to the view.
    private func deliver(_ event: NSEvent) {
        guard let web else { return }
        switch event.type {
        case .leftMouseDown: web.mouseDown(with: event)
        case .leftMouseUp: web.mouseUp(with: event)
        case .leftMouseDragged: web.mouseDragged(with: event)
        case .mouseMoved: web.mouseMoved(with: event)
        case .keyDown: web.keyDown(with: event)
        case .keyUp: web.keyUp(with: event)
        case .flagsChanged: web.flagsChanged(with: event)
        default: break
        }
    }

    // WebKit sends a key to the focused frame of the view that holds the window's focus, so the view takes it first.
    // A lent tab and a shown task page sit in the user's window, where taking the focus would pull it out of the field the user types in.
    private func focusView() {
        guard let web, let window = web.window as? AgentPanel, window.firstResponder !== web else { return }
        window.makeFirstResponder(web)
    }

    private func hover(_ args: [String: JSON]) throws -> Bool {
        let web = try liveView
        guard WebKitSPI.simulateMouseMove.present else { return false }
        let event = try mouseEvent(.mouseMoved, args, clicks: 0)
        // A move would carry a button the user holds anywhere on the Mac and drag in the page, so it reads the agent's own buttons.
        AgentButtons.install()
        AgentButtons.held = rig.buttons
        defer { AgentButtons.held = nil }
        (web as? PageWebView)?.reachesAll = true
        defer { (web as? PageWebView)?.reachesAll = false }
        WebKitSPI.simulateMouseMove.send(web, event)
        return true
    }

    // The view's own menu would open on the user's screen and hold the main thread, so only a WebKit that lets Hush drop it right clicks.
    private func buttonEvents(_ args: [String: JSON]) throws -> (down: NSEvent.EventType, up: NSEvent.EventType, drag: NSEvent.EventType) {
        switch args["button"]?.string ?? "left" {
        case "left": return (.leftMouseDown, .leftMouseUp, .leftMouseDragged)
        case "right":
            guard WebKitSPI.holdsMenu else {
                throw ControlFailure("not_on_webkit", "this WebKit can't hold back the view's own menu, so only the left button clicks")
            }
            return (.rightMouseDown, .rightMouseUp, .rightMouseDragged)
        default:
            throw ControlFailure("not_on_webkit", "only the left and right buttons click on WebKit")
        }
    }

    private func press(_ event: NSEvent) {
        guard let web else { return }
        AgentButtons.install()
        switch event.type {
        case .leftMouseDown:
            rig.buttons |= 1
            rig.dragged = false
        case .leftMouseDragged: rig.dragged = true
        case .leftMouseUp: rig.buttons &= ~1
        case .rightMouseDown: rig.buttons |= 2
        case .rightMouseUp: rig.buttons &= ~2
        default: break
        }
        AgentButtons.held = rig.buttons
        (web as? PageWebView)?.agentPresses = true
        defer {
            AgentButtons.held = nil
            (web as? PageWebView)?.agentPresses = false
        }
        switch event.type {
        case .leftMouseDown:
            (web as? PageWebView)?.agentDownAt = event.timestamp
            // A Control click asks for the page's menu the way a right click does.
            if event.modifierFlags.contains(.control) { rig.menuOwed = true }
            deliver(event)
        case .rightMouseDown:
            rig.menuOwed = true
            web.rightMouseDown(with: event)
        case .rightMouseUp: web.rightMouseUp(with: event)
        case .rightMouseDragged: web.rightMouseDragged(with: event)
        default: deliver(event)
        }
        if rig.menuOwed, event.type == .rightMouseUp || event.type == .leftMouseUp {
            WebKitSPI.afterMouseEvents(web) { [weak rig] in rig?.menuOwed = false }
        }
    }

    private static let agentKeys = NSHashTable<NSEvent>.weakObjects()
    static func sentByAgent(_ key: NSEvent) -> Bool { agentKeys.contains(key) }

    // AppKit passes a name the page doesn't take up to the window, and paste: reads the user's clipboard, so only these two run.
    private static let agentSelectors = ["selectAll:", "deleteBackward:"]

    private func input(_ args: [String: JSON]) async throws -> JSON {
        let kind = try args.required("kind")
        let web = try liveView
        let rig = rig
        // A press's claim on the next menu ends when the agent moves on to its next input.
        if rig.buttons == 0 {
            rig.menuOwed = false
            rig.ownMenu = false
        }
        switch kind {
        case "click", "down", "up":
            let types = try buttonEvents(args)
            let count = Int(args["clicks"]?.number ?? 1)
            if kind != "up" { _ = try? hover(args) }
            if kind == "click" {
                for n in 1...max(count, 1) {
                    press(try mouseEvent(types.down, args, clicks: n))
                    press(try mouseEvent(types.up, args, clicks: n))
                }
            } else {
                if kind == "up", types.up == .leftMouseUp, rig.buttons & 1 != 0, rig.dragged {
                    await WebKitSPI.mouseEventsDone(web)
                    guard stillDrives(rig) else { throw Self.wentAway }
                }
                press(try mouseEvent(kind == "down" ? types.down : types.up, args, clicks: count))
            }
            return ["sent": true]
        case "drag":
            press(try mouseEvent(try buttonEvents(args).drag, args, clicks: 1))
            return ["sent": true]
        case "move":
            guard try hover(args) else {
                throw ControlFailure("not_on_webkit", "hover needs WebKit's _simulateMouseMove:, which this WebKit lacks")
            }
            return ["sent": true]
        // An older Hush runs the user's own menu item for a Cmd+V its page leaves alone, so such keys come as a shortcut, which it refuses.
        case "key", "shortcut":
            focusView()
            let chars = args["chars"]?.string ?? ""
            let code = UInt16(args["code"]?.number ?? 0)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: Self.flags(args),
                                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: web.window?.windowNumber ?? 0,
                                                   context: nil, characters: chars, charactersIgnoringModifiers: args["unmod"]?.string ?? chars,
                                                   isARepeat: false, keyCode: code) else {
                    throw ControlFailure("input_failed", "NSEvent refused the key \(chars)")
                }
                Self.agentKeys.add(event)
                deliver(event)
            }
            return ["sent": true]
        case "insert":
            focusView()
            let text = args["text"]?.string ?? ""
            // WKWebView takes NSTextInputClient calls without declaring the protocol, so the cast happens at run time.
            guard let client = (web as AnyObject) as? NSTextInputClient else { throw ControlFailure("input_failed", "the view takes no text input") }
            client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            return ["sent": true]
        case "selector":
            let selector = try args.required("selector")
            guard Self.agentSelectors.contains(selector) else {
                throw ControlFailure("bad_args", "args.selector must be \(Self.agentSelectors.joined(separator: " or "))")
            }
            focusView()
            return ["sent": JSON(web.tryToPerform(NSSelectorFromString(selector), with: nil))]
        default:
            throw ControlFailure("bad_args", "args.kind must be click, down, up, drag, move, key, shortcut, insert or selector")
        }
    }

    // An agent's right click is for the page's own contextmenu handler, so WebKit gets no menu to show for it.
    @objc(_webView:getContextMenuFromProposedMenu:forElement:userInfo:completionHandler:)
    func pageMenu(_ webView: WKWebView, proposed menu: NSMenu, element: AnyObject, userInfo: AnyObject?, completionHandler: @escaping (NSMenu?) -> Void) {
        guard let rig = agentRig, rig.menuOwed else {
            return completionHandler(contextMenu(webView, menu: menu, element: element as? NSObject))
        }
        rig.menuOwed = false
        Log.line("webkit: held back the page menu for an agent's right click")
        completionHandler(nil)
    }

    // MARK: Shots

    // A check reads a few pixels back, so a picture that only has the right size can't pass.
    private static func samples(_ rep: NSBitmapImageRep, _ args: [String: JSON]) -> JSON {
        .array((args["sample"]?.array ?? []).map { point in
            let xy = point.array?.compactMap(\.number) ?? []
            guard xy.count == 2, let color = rep.colorAt(x: Int(xy[0]), y: Int(xy[1]))?.usingColorSpace(.sRGB) else { return "none" }
            return JSON(String(format: "#%02x%02x%02x", Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255)))
        })
    }

    // A name the caller sent overwrites its last picture, as a step's frame does, and a shot with none takes the task's next number.
    private func saveShot(_ data: Data, _ ext: String, _ args: [String: JSON], in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let name = args["file"]?.string.map({ ($0 as NSString).lastPathComponent }), !name.isEmpty, !name.hasPrefix(".") {
            let file = folder.appending(path: name)
            try data.write(to: file)
            return file
        }
        var number = ShotNumber.next(after: try FileManager.default.contentsOfDirectory(atPath: folder.path))
        while true {
            let file = folder.appending(path: "\(number).\(ext)")
            do {
                try data.write(to: file, options: .withoutOverwriting)
                return file
            } catch CocoaError.fileWriteFileExists {
                number += 1
            }
        }
    }

    // A shot lands in the task's shots folder and only its path comes back, since a picture would crowd the control link.
    private func shot(_ args: [String: JSON], folder: URL) async throws -> JSON {
        if args["full"]?.bool == true { return try await fullShot(args, folder: folder) }
        let web = try liveView
        let conf = WKSnapshotConfiguration()
        if let rect = args["rect"]?.array?.compactMap(\.number), rect.count == 4 {
            conf.rect = CGRect(x: rect[0] * zoom, y: rect[1] * zoom, width: rect[2] * zoom, height: rect[3] * zoom)
        }
        let scale = web.window?.backingScaleFactor ?? 2
        // snapshotWidth is in points and the picture comes at the window's scale, so a pixel width is divided by it.
        if let width = args["width"]?.number { conf.snapshotWidth = NSNumber(value: width / scale) }
        conf.afterScreenUpdates = true
        let image: NSImage = try await withCheckedThrowingContinuation { done in
            let once = AnswerOnce(resuming: done)
            web.takeSnapshot(with: conf) { image, error in
                if let image { return once.answer(.success(image)) }
                once.answer(.failure(ControlFailure("shot_failed", error?.localizedDescription ?? "takeSnapshot gave no image")))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { once.answer(.failure(ControlFailure("timeout", "takeSnapshot gave no image in 10 s"))) }
        }
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw ControlFailure("shot_failed", "takeSnapshot gave an image with no bitmap")
        }
        let rep = NSBitmapImageRep(cgImage: cg)
        let jpeg = args["jpeg"]?.number
        let data = jpeg.map { rep.representation(using: .jpeg, properties: [.compressionFactor: $0]) } ?? rep.representation(using: .png, properties: [:])
        guard let data else { throw ControlFailure("shot_failed", "the picture didn't encode") }
        let file = try saveShot(data, jpeg == nil ? "png" : "jpg", args, in: folder)
        return ["path": JSON(file.path), "width": JSON(cg.width), "height": JSON(cg.height), "bytes": JSON(data.count),
                "samples": Self.samples(rep, args)]
    }

    // takeSnapshot draws only what the view shows, so a full page prints to a PDF with screen media and draws it once.
    private func fullShot(_ args: [String: JSON], folder: URL) async throws -> JSON {
        let web = try liveView
        let data: Data = try await withCheckedThrowingContinuation { done in
            let once = AnswerOnce(resuming: done)
            web.createPDF(configuration: WKPDFConfiguration()) { result in
                switch result {
                case .success(let data): once.answer(.success(data))
                case .failure(let error): once.answer(.failure(ControlFailure("shot_failed", error.localizedDescription)))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { once.answer(.failure(ControlFailure("timeout", "createPDF gave nothing in 20 s"))) }
        }
        guard let pdf = NSPDFImageRep(data: data) else { throw ControlFailure("shot_failed", "the page's PDF didn't read back") }
        let scale = web.window?.backingScaleFactor ?? 2
        let size = pdf.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw ControlFailure("shot_failed", "no bitmap for a \(Int(size.width)) by \(Int(size.height)) page")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        pdf.draw(in: NSRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { throw ControlFailure("shot_failed", "the picture didn't encode") }
        let file = try saveShot(png, "png", args, in: folder)
        return ["path": JSON(file.path), "width": JSON(rep.pixelsWide), "height": JSON(rep.pixelsHigh), "bytes": JSON(png.count),
                "samples": Self.samples(rep, args)]
    }
}

extension HushPage {
    // A page Claude has hands Hush every window.open, so one no click started opens nothing, as under Chromium's blocker, and the task hears of it.
    func agentTurnsDown(_ action: WKNavigationAction) -> Bool {
        guard agentRig?.taskScripts != nil, !isUsers, action.userInitiated == false else { return false }
        Log.line("webkit: turned down a task page's pop-up that no click opened")
        onRefused?(.popup(site: url?.site ?? "This page"))
        return true
    }

    // WebKit reports nothing when a page's beforeunload keeps it and leaves the declined address as its URL, so the agent hears where the page stayed.
    func agentStayed() {
        guard let rig = agentRig, let web else { return }
        web.runQuietly("location.href", in: nil, in: AgentMessages.hushWorld) { [weak rig] result in
            let href = (try? result.get()) as? String
            rig?.send(["type": "nav", "phase": "fail", "url": JSON(href), "main": true, "stayed": true,
                       "text": "net::ERR_ABORTED, the page's beforeunload handler kept the page"])
        }
    }
}

private extension JSON {
    var objectValue: [String: JSON]? {
        if case .object(let object) = self { object } else { nil }
    }
}
