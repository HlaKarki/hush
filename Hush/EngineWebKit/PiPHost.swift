import AppKit
import HushCore
import ObjectiveC
import WebKit

// PIPAgent draws WebKit's floating video outside Hush where a test can't keep it off a screen, so Hush floats the view in PiPWindow instead.
@MainActor
enum PiPHost {
    static let ready: Bool = install()
    // Swizzled methods read this on any thread, so boot sets it before the first profile reads `ready`.
    nonisolated(unsafe) static var testing = false
    // A test page plays only media with no sound, so this test switch lets a playing silent video float on leave.
    static var silentFloats = false
    static let silentFlag = "--hush-silent-floats"

    struct Entry {
        let content: NSViewController
        let view: NSView
        let pip: NSObject
        let size: NSSize
        let playing: Bool
    }

    private static var entering: Entry?
    private static var claimed = false
    private static let taken = NSHashTable<NSViewController>.weakObjects()
    private static let floating = NSHashTable<NSObject>.weakObjects()
    // WebKit's leave call names no video and comes inside a panel close, so a page reads here which video left.
    private(set) static weak var closing: NSObject?
    // Hush has one panel, so a page that floats a second video takes it from the first.
    static weak var holder: HushPage?

    private static let present = NSSelectorFromString("presentViewControllerAsPictureInPicture:")
    private static let dismiss = NSSelectorFromString("dismissViewController:")
    private static let didClose = NSSelectorFromString("pipDidClose:")
    private static let shouldClose = NSSelectorFromString("pipShouldClose:")

    private static func install() -> Bool {
        _ = dlopen("/System/Library/PrivateFrameworks/PIP.framework/PIP", RTLD_NOW)
        guard let pip = NSClassFromString("PIPViewController"), let presenting = class_getInstanceMethod(pip, present),
              let dismissing = class_getInstanceMethod(pip, dismiss) else {
            Log.line("webkit: no PIPViewController to take a floating video from, so Picture in Picture stays off")
            return false
        }
        typealias Dismiss = @convention(c) (NSObject, Selector, NSViewController) -> Void
        let forward = unsafeBitCast(method_getImplementation(dismissing), to: Dismiss.self)
        let take: @convention(block) (NSObject, NSViewController) -> Void = { pip, content in
            MainActor.assumeIsolated { took(content, from: pip) }
        }
        let give: @convention(block) (NSObject, NSViewController) -> Void = { pip, content in
            MainActor.assumeIsolated {
                guard taken.contains(content) else { return forward(pip, dismiss, content) }
                taken.remove(content)
                floating.remove(pip)
                // WebKit marks the exit right after this returns and then waits for the panel to say it closed, so that comes a turn later.
                DispatchQueue.main.async { closed(pip) }
            }
        }
        class_replaceMethod(pip, present, imp_implementationWithBlock(take), method_getTypeEncoding(presenting))
        class_replaceMethod(pip, dismiss, imp_implementationWithBlock(give), method_getTypeEncoding(dismissing))
        guardOtherPaths(pip)
        return true
    }

    private enum Shape { case object, objects, rect }

    // WebKit 22625 calls none of these, and each would reach the Mac's own panel, so a test instance never forwards one.
    private static let otherPaths: [(name: String, shape: Shape)] = [
        ("presentViewControllerAsPictureInPicture:completionHandler:", .objects),
        ("animatePresentationOfViewController:fromViewController:", .objects),
        ("dismissPictureInPictureWithCompletionHandler:", .object),
        ("dismissViewControllerWithFlyback:", .object),
        ("dismissPictureInPictureByRestoringToView:completionHandler:", .objects),
        ("dismissPictureInPictureByRestoringToRect:inWindow:completionHandler:", .rect),
        ("animateDismissalOfViewController:fromViewController:", .objects),
    ]

    private static func guardOtherPaths(_ pip: AnyClass) {
        typealias Object = @convention(c) (NSObject, Selector, AnyObject?) -> Void
        typealias Objects = @convention(c) (NSObject, Selector, AnyObject?, AnyObject?) -> Void
        typealias Rect = @convention(c) (NSObject, Selector, CGRect, AnyObject?, AnyObject?) -> Void
        for (name, shape) in otherPaths {
            let selector = NSSelectorFromString(name)
            let method = class_getInstanceMethod(pip, selector)
            if let line = SwizzleShape.mismatch("PIPViewController \(name)", encodings: method.map(encodings(of:)), expected: kinds(shape), testing: testing) {
                Log.line(line)
                continue
            }
            guard let method else { continue }
            let imp = method_getImplementation(method)
            let block: Any
            switch shape {
            case .object:
                let forward = unsafeBitCast(imp, to: Object.self)
                block = { (me: NSObject, a: AnyObject?) in if passes(name) { forward(me, selector, a) } } as @convention(block) (NSObject, AnyObject?) -> Void
            case .objects:
                let forward = unsafeBitCast(imp, to: Objects.self)
                block = { (me: NSObject, a: AnyObject?, b: AnyObject?) in if passes(name) { forward(me, selector, a, b) } }
                    as @convention(block) (NSObject, AnyObject?, AnyObject?) -> Void
            case .rect:
                let forward = unsafeBitCast(imp, to: Rect.self)
                block = { (me: NSObject, rect: CGRect, a: AnyObject?, b: AnyObject?) in if passes(name) { forward(me, selector, rect, a, b) } }
                    as @convention(block) (NSObject, CGRect, AnyObject?, AnyObject?) -> Void
            }
            class_replaceMethod(pip, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
        }
    }

    private static func kinds(_ shape: Shape) -> [SwizzleShape.Kind] {
        switch shape {
        case .object: [.object]
        case .objects: [.object, .object]
        case .rect: [.rect, .object, .object]
        }
    }

    private static func encodings(of method: Method) -> [String] {
        (2..<method_getNumberOfArguments(method)).map { index in
            method_copyArgumentType(method, index).map { pointer in
                defer { free(pointer) }
                return String(cString: pointer)
            } ?? ""
        }
    }

    nonisolated private static func passes(_ name: String) -> Bool {
        guard testing else {
            Log.line("webkit: PIPViewController \(name) goes to the Mac's own panel")
            return true
        }
        Log.line(name == "presentViewControllerAsPictureInPicture:completionHandler:" ? "FAIL webkit presented PiP through the completion handler variant"
                 : "FAIL webkit called PIPViewController \(name), which reaches the Mac's own panel")
        return false
    }

    private static func took(_ content: NSViewController, from pip: NSObject) {
        taken.add(content)
        floating.add(pip)
        let view = content.view
        // WebKit puts the view over the page's window to fly it to the Mac's panel, so it leaves there at once.
        view.removeFromSuperview()
        let entry = Entry(content: content, view: view, pip: pip, size: size(of: pip) ?? view.frame.size, playing: playing(pip))
        // WebKit marks the entry once this returns and reads the view's first resize as the panel's arrival, so the resize comes a turn later.
        DispatchQueue.main.async { arrive(entry) }
    }

    private static func arrive(_ entry: Entry) {
        guard taken.contains(entry.content) else { return }
        let view = entry.view
        let mask = view.autoresizingMask
        // A view with no superview resizes to nothing under its mask, so the resize that announces the entry runs with none.
        view.autoresizingMask = []
        view.setFrameSize(entry.size)
        entering = entry
        claimed = false
        view.resize(withOldSuperviewSize: view.frame.size)
        entering = nil
        if view.autoresizingMask.isEmpty { view.autoresizingMask = mask }
        guard !claimed else { return }
        Log.line("webkit: a floating video came from no page of Hush's, so it goes back")
        floating.remove(entry.pip)
        closed(entry.pip)
    }

    private static func closed(_ pip: NSObject) {
        closing = pip
        tell(pip, didClose)
        closing = nil
    }

    static func floats(_ pip: NSObject) -> Bool { floating.contains(pip) }

    // The page WebKit names in its delegate call takes the view whose entry runs now.
    static func claim() -> Entry? {
        guard let entering, !claimed else { return nil }
        claimed = true
        return entering
    }

    // WebKit's own close button path, for a video the page's script can't reach.
    static func close(_ pip: NSObject) { tell(pip, shouldClose) }

    private static func tell(_ pip: NSObject, _ selector: Selector) {
        guard let delegate = delegate(of: pip), delegate.responds(to: selector) else { return }
        _ = delegate.perform(selector, with: pip)
    }

    private static func delegate(of pip: NSObject) -> NSObject? {
        let getter = NSSelectorFromString("delegate")
        guard pip.responds(to: getter) else { return nil }
        return pip.perform(getter)?.takeUnretainedValue() as? NSObject
    }

    // WebKit sets the panel's aspect ratio to the video's own size.
    private static func size(of pip: NSObject) -> NSSize? {
        guard pip.responds(to: NSSelectorFromString("aspectRatio")), let size = (pip.value(forKey: "aspectRatio") as? NSValue)?.sizeValue,
              size.width > 0, size.height > 0 else { return nil }
        return size
    }

    private static func playing(_ pip: NSObject) -> Bool {
        guard let delegate = delegate(of: pip), delegate.responds(to: NSSelectorFromString("isPlaying")) else { return true }
        return (delegate.value(forKey: "playing") as? Bool) ?? true
    }
}

// What a page's floating video is doing, which its script reports.
@MainActor
final class PagePiPState {
    struct Report {
        var playing: Bool
        var time: Double
        var duration: Double
        var rate: Double
        var at: TimeInterval
        var size: NSSize
    }

    // A frame's document where a video plays that could float, named by its script.
    struct Frame {
        let info: WKFrameInfo
        let heard: Int
    }

    var shown: PagePiP?
    weak var pip: NSObject?
    var asked = false
    var exiting = false
    var exits = 0
    // An exit asked before the floating frame reported in waits for that report, with whether it pauses.
    var waitingExit: Bool?
    var frames: [String: Frame] = [:]
    var heard = 0
    // The frame whose document holds the floating video, which takes the panel's exit, play and seek.
    var frame: (doc: String, info: WKFrameInfo)?
    var report: Report?

    var floats: Bool { !frames.isEmpty }
    var floatingFrame: (doc: String, frame: Frame)? { frames.max { $0.value.heard < $1.value.heard }.map { ($0.key, $0.value) } }

    static let handler = "hushPiP"
    // A page can make frames without end, so Hush keeps the reports of this many.
    static let mostFrames = 64

    // Hush's own world in every frame, so a page can't call these or see what they report.
    static let script = """
        (() => {
          if (\(PageDOM.own("__hushPiP"))) return;
          \(PageDOM.script)
          const doc = Math.random().toString(36).slice(2, 12);
          const post = body => { try { window.webkit.messageHandlers.\(handler).postMessage({ doc, ...body }); } catch {} };
          const seen = new Set();
          let current = null;
          let ticked = 0;
          const floats = v => !v.paused && !v.ended && !v.muted && v.videoWidth > 0 && !v.disablePictureInPicture;
          // WebKit empties the document's element when an older video leaves after a newer one came, so the video's own mode says which floats.
          const floating = () => dom.get(document, "pictureInPictureElement") ?? [...seen].find(v => v.webkitPresentationMode === "picture-in-picture") ?? null;
          const report = () => {
            let any = false;
            for (const v of seen) {
              if (!v.isConnected) seen.delete(v);
              else if (floats(v)) any = true;
            }
            const el = floating();
            const pip = el instanceof HTMLVideoElement ? { playing: !el.paused && !el.ended, time: el.currentTime,
              duration: Number.isFinite(el.duration) ? el.duration : 0, rate: el.playbackRate, width: el.videoWidth, height: el.videoHeight } : null;
            post({ floats: any, pip });
          };
          const heard = event => {
            const el = event.target;
            if (!(el instanceof HTMLVideoElement)) return;
            if (event.type === "timeupdate") {
              if (el !== floating() || performance.now() - ticked < 1000) return;
              ticked = performance.now();
            }
            seen.add(el);
            if (event.type === "play" || event.type === "playing") current = el;
            report();
          };
          for (const kind of ["play", "playing", "pause", "ended", "emptied", "volumechange", "seeked", "ratechange", "durationchange",
            "loadedmetadata", "resize", "timeupdate", "enterpictureinpicture", "leavepictureinpicture"]) dom.call(document, "addEventListener", kind, heard, true);
          addEventListener("pagehide", () => post({ floats: false, pip: null }));
          const pick = () => current && current.isConnected && floats(current) ? current : [...seen].find(floats);
          const start = async () => {
            const v = pick();
            if (!v) return "none";
            try { await v.requestPictureInPicture(); return "ok"; } catch (error) { return String(error && error.name); }
          };
          const exit = stop => {
            const el = floating();
            if (!el) return false;
            if (stop) el.pause();
            if (el === dom.get(document, "pictureInPictureElement")) dom.call(document, "exitPictureInPicture").catch(() => {});
            else el.webkitSetPresentationMode("inline");
            return true;
          };
          const play = on => {
            const el = floating();
            if (!el) return false;
            if (on) el.play().catch(() => {}); else el.pause();
            return true;
          };
          const seek = t => {
            const el = floating();
            if (!el) return false;
            el.currentTime = t;
            return true;
          };
          Object.defineProperty(window, "__hushPiP", { value: Object.freeze({ start, exit, play, seek }) });
        })();
        """

    // Only a DOMException's name goes in the log, since a page can't put text of its own there.
    static let errorNames: Set<String> = [
        "AbortError", "ConstraintError", "DataCloneError", "DataError", "EncodingError", "HierarchyRequestError", "IndexSizeError",
        "InvalidAccessError", "InvalidCharacterError", "InvalidModificationError", "InvalidNodeTypeError", "InvalidStateError",
        "NamespaceError", "NetworkError", "NoModificationAllowedError", "NotAllowedError", "NotFoundError", "NotReadableError",
        "NotSupportedError", "OperationError", "OptOutError", "QuotaExceededError", "ReadOnlyError", "SecurityError", "SyntaxError",
        "TimeoutError", "TransactionInactiveError", "TypeMismatchError", "URLMismatchError", "UnknownError", "VersionError",
        "WrongDocumentError",
    ]
}

private final class PiPMessages: NSObject, WKScriptMessageHandler {
    static let shared = PiPMessages()

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let doc = body["doc"] as? String, doc.count <= 16,
              let page = (message.webView as? PageWebView)?.owner else { return }
        page.pipReported(doc: doc, from: message.frameInfo, floats: body["floats"] as? Bool == true, pip: body["pip"] as? [String: Any])
    }
}

extension HushPage {
    private static let pipUserScript = WKUserScript(source: PagePiPState.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)

    static func addPiP(to configuration: WKWebViewConfiguration) {
        guard PiPHost.ready else { return }
        let content = configuration.userContentController
        content.addUserScript(pipUserScript)
        content.add(PiPMessages.shared, contentWorld: .defaultClient, name: PagePiPState.handler)
    }

    private var pipHost: String { profile.logged(url?.host() ?? "a page") }

    // WebKit calls this as the video lands in the panel and again once it has left.
    @objc(_webView:hasVideoInPictureInPictureDidChange:)
    func webView(_ webView: WKWebView, hasVideoInPictureInPictureDidChange inPiP: Bool) {
        guard webView === web else { return }
        guard inPiP else {
            // An older video of this page can leave after a newer one came, so its leave ends only what it floated.
            if let gone = PiPHost.closing, gone !== pipState.pip { return }
            return pipEnded()
        }
        guard let entry = PiPHost.claim() else {
            if PiPHost.testing { Log.line("FAIL webkit floated a video Hush never took, so it sits in the Mac's own panel") }
            return turnDownPiP("no video view")
        }
        let older = pipState.pip
        pipState.pip = entry.pip
        if PiPHost.testing, PiPTurnDowns.armed > 0 {
            PiPTurnDowns.armed -= 1
            return turnDownPiP("a test asked")
        }
        guard pipPresenter != nil else { return turnDownPiP("not the user's tab") }
        guard !closing else { return turnDownPiP("the tab is closing") }
        if let other = PiPHost.holder, other !== self { other.endPiP(stopPlayback: false) }
        // WebKit never takes back a video this page floated before when it floats another, so that one goes through its close button.
        if let older, older !== entry.pip, PiPHost.floats(older) { PiPHost.close(older) }
        PiPHost.holder = self
        // A turn-down's exit can still be on its way, so a PiP Hush takes moves the count on and that exit's timer does nothing.
        pipState.exiting = false
        pipState.exits += 1
        pipState.waitingExit = nil
        let byHush = pipState.asked
        pipState.asked = false
        pipState.shown = PagePiP(view: entry.view, size: entry.size, playing: entry.playing, byHush: byHush)
        Log.line("pip from \(pipHost)\(byHush ? ", started by Hush" : "")")
        pipPresenter?.pipShown(self)
    }

    var canAutoPiP: Bool { !closing && pip == nil && (isAudible || PiPHost.silentFloats) && audio != .muted && pipState.floats }

    @discardableResult
    func startPiP() -> Bool {
        guard web != nil else { return false }
        Log.line("auto pip for \(pipHost)")
        pipState.asked = true
        floatNewest()
        return true
    }

    // A frame that went away or was rewritten leaves its last report behind, and one that left during the ask leaves none, so either drops out and the next newest tries.
    private func floatNewest() {
        let newest = pipState.floatingFrame
        web?.callAsyncJavaScript("return await \(PageDOM.own("__hushPiP"))?.start() ?? 'missing'", arguments: [:], in: newest?.frame.info, in: .defaultClient) { [weak self] result in
            guard let self else { return }
            let answer: String
            switch result {
            case .success(let value): answer = value as? String ?? "other"
            case .failure: answer = "no answer"
            }
            guard answer != "ok" else { return }
            if let newest, ["none", "missing", "no answer"].contains(answer), (pipState.frames[newest.doc]?.heard ?? newest.frame.heard) == newest.frame.heard {
                pipState.frames[newest.doc] = nil
                if pipState.asked, pip == nil, pipState.floats { return floatNewest() }
            }
            pipState.asked = false
            Log.line("auto pip failed for \(pipHost): \(Self.pipAnswer(answer))")
        }
    }

    private static func pipAnswer(_ answer: String) -> String {
        ["none": "no video plays", "missing": "no PiP script", "no answer": "no answer from the frame", "false": "the frame has no PiP video"][answer]
            ?? (PagePiPState.errorNames.contains(answer) ? answer : "other")
    }

    func endPiP(stopPlayback: Bool) {
        guard pip != nil, !pipState.exiting else { return }
        leavePiP(stop: stopPlayback)
    }

    // The frame can be gone, never answer, or keep the video, so WebKit's own close button path takes it after a second.
    private func leavePiP(stop: Bool) {
        pipState.exiting = true
        pipState.exits += 1
        let exit = pipState.exits
        if let frame = pipState.frame?.info { askExit(in: frame, stop: stop) } else { pipState.waitingExit = stop }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, pipState.exiting, pipState.exits == exit else { return }
            Log.line("pip exit missed \(pipHost), so WebKit's close button path takes the video")
            if let pip = pipState.pip { PiPHost.close(pip) }
            pipEnded()
        }
    }

    private func askExit(in frame: WKFrameInfo, stop: Bool) {
        web?.callAsyncJavaScript("return \(PageDOM.own("__hushPiP"))?.exit(stop) ?? false", arguments: ["stop": stop], in: frame, in: .defaultClient) { _ in }
    }

    func setPiPPlaying(_ playing: Bool) {
        guard pip != nil else { return }
        web?.callAsyncJavaScript("return \(PageDOM.own("__hushPiP"))?.play(on) ?? false", arguments: ["on": playing], in: pipState.frame?.info, in: .defaultClient) { [weak self] in
            self?.pipCalled(playing ? "play" : "pause", $0)
        }
    }

    // The page reports its time on a seek and once a second, so the panel's clock runs on from the last report.
    var pipPosition: (time: Double, duration: Double)? {
        guard pip != nil, let report = pipState.report, report.duration > 0 else { return nil }
        let moved = report.playing ? report.rate * (ProcessInfo.processInfo.systemUptime - report.at) : 0
        return (min(max(report.time + moved, 0), report.duration), report.duration)
    }

    func seekPiP(to seconds: Double) {
        guard pip != nil else { return }
        pipState.report?.time = seconds
        pipState.report?.at = ProcessInfo.processInfo.systemUptime
        web?.callAsyncJavaScript("return \(PageDOM.own("__hushPiP"))?.seek(t) ?? false", arguments: ["t": seconds], in: pipState.frame?.info, in: .defaultClient) { [weak self] in
            self?.pipCalled("seek", $0)
        }
    }

    private func pipCalled(_ what: String, _ result: Result<Any, any Error>) {
        if case .success(let value) = result, value as? Bool == true { return }
        let answer = if case .success = result { "false" } else { "no answer" }
        Log.line("pip \(what) failed for \(pipHost): \(Self.pipAnswer(answer))")
    }

    func pipEnded() {
        pipState.asked = false
        pipState.exiting = false
        pipState.waitingExit = nil
        pipState.frame = nil
        pipState.report = nil
        guard pipState.shown != nil else { return }
        pipState.shown = nil
        if PiPHost.holder === self { PiPHost.holder = nil }
        Log.line("pip over for \(pipHost)")
        pipPresenter?.pipEnded(self)
    }

    // A new document's frames start over, so their old reports leave with it.
    func forgetPiPFrames() {
        pipState.frames = [:]
    }

    private func turnDownPiP(_ why: String) {
        Log.line("pip from \(pipHost) turned down: \(why)")
        pipState.asked = false
        leavePiP(stop: false)
    }

    fileprivate func pipReported(doc: String, from frame: WKFrameInfo, floats: Bool, pip body: [String: Any]?) {
        if !floats {
            pipState.frames[doc] = nil
        } else if pipState.frames[doc] != nil || pipState.frames.count < PagePiPState.mostFrames {
            pipState.heard += 1
            pipState.frames[doc] = PagePiPState.Frame(info: frame, heard: pipState.heard)
        }
        if body != nil {
            pipState.frame = (doc, frame)
            if let stop = pipState.waitingExit {
                pipState.waitingExit = nil
                askExit(in: frame, stop: stop)
            }
        }
        // Another frame's report says nothing about the floating video, so only its own frame's report changes it.
        guard body != nil || pipState.frame?.doc == doc else { return }
        let number = { (key: String) in (body?[key] as? NSNumber)?.doubleValue ?? 0 }
        pipState.report = body.map { _ in
            PagePiPState.Report(playing: body?["playing"] as? Bool == true, time: number("time"), duration: number("duration"),
                                rate: number("rate"), at: ProcessInfo.processInfo.systemUptime, size: NSSize(width: number("width"), height: number("height")))
        }
        guard var shown = pipState.shown, let report = pipState.report else { return }
        let size = report.size.width > 0 && report.size.height > 0 ? report.size : shown.size
        guard report.playing != shown.playing || size != shown.size else { return }
        shown.playing = report.playing
        shown.size = size
        pipState.shown = shown
        pipPresenter?.pipChanged(self)
    }
}
