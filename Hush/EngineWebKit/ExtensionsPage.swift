import AppKit
import HushCore
import UniformTypeIdentifiers
import WebKit

// Hush's own list of a Space's extensions at hush://extensions.
@MainActor
final class ExtensionsPage: NSObject, WKURLSchemeHandler, WKScriptMessageHandlerWithReply {
    static let host = "extensions"
    static let address = "\(OwnPages.scheme)://\(host)"
    static let shared = ExtensionsPage()
    private static let handler = "hushExtensions"

    private static let document: String? = Bundle.main.url(forResource: "ExtensionsPage", withExtension: "html")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    static let privateNote = "A private window can't add an extension."

    static func shows(_ url: URL?) -> Bool { OwnPages.own(url)?.host() == host }

    static func add(to configuration: WKWebViewConfiguration) {
        configuration.userContentController.addScriptMessageHandler(shared, contentWorld: .page, name: handler)
    }

    // Every view serves hush://, so the list loads only in a view made for it, which is the one that hears its messages.
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let address = task.request.url, Self.shows(address), task.request.mainDocumentURL == address,
              ProfileExtensions.host(of: webView.configuration.webExtensionController)?.fits(webView, address) == true else {
            return task.didFailWithError(URLError(.unsupportedURL))
        }
        guard let html = Self.document.map({ Data($0.utf8) }) else {
            Log.line("FAIL webkit: no ExtensionsPage.html in the bundle")
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        task.didReceive(URLResponse(url: address, mimeType: "text/html", expectedContentLength: html.count, textEncodingName: "utf-8"))
        task.didReceive(html)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    // The list can add and remove an extension, so only the list's own main frame is answered.
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        let origin = message.frameInfo.securityOrigin
        guard message.frameInfo.isMainFrame, origin.protocol == OwnPages.scheme, origin.host == Self.host, let view = message.webView,
              let host = ProfileExtensions.host(of: view.configuration.webExtensionController),
              let body = message.body as? [String: Any], let verb = body["verb"] as? String else {
            return replyHandler(nil, "not the extension list")
        }
        let id = body["id"] as? String ?? ""
        if ["load", "file", "store", "developer", "reload", "group", "later"].contains(verb), (view as? PageWebView)?.owner?.profile.isPrivate == true {
            return replyHandler(Self.failed(Self.privateNote), nil)
        }
        switch verb {
        case "list":
            let waiting = HushPage.waitingUpdates()
            let asking = (view as? PageWebView)?.owner
            let rows = host.installed().map { item -> [String: Any] in
                let version = host.version(of: item.id) ?? ""
                let update = item.enabled ? waiting[item.id].flatMap { ChromeVersion.newer($0, than: version) ? $0 : nil } : nil
                return ["id": item.id, "name": item.name, "version": version, "update": update ?? NSNull(), "permissions": host.granted(item.id),
                        "options": host.context(item.id)?.optionsPageURL != nil, "summary": item.summary, "icon": host.iconURL(of: item.id) ?? NSNull(),
                        "on": item.enabled, "limited": item.limits, "inPrivate": item.inPrivate,
                        "where": asking.flatMap { Self.spacesLine(of: item.id, for: $0) } ?? NSNull()]
            }
            replyHandler(["rows": rows, "status": Self.status(HushPage.updateLine()), "developer": HushPage.extensionsDeveloper(),
                          "private": asking?.profile.isPrivate == true, "space": asking.map { HushPage.extensionSpaceName($0) } ?? "",
                          "store": HushPage.storeHome().absoluteString], nil)
        case "permissions":
            replyHandler(host.granted(id), nil)
        case "remove":
            guard let page = (view as? PageWebView)?.owner else { return replyHandler(false, nil) }
            host.askToRemove(id, shown: body["name"] as? String, on: page) { replyHandler($0, nil) }
        case "load":
            guard let page = (view as? PageWebView)?.owner else { return replyHandler(nil, nil) }
            host.askToLoad(from: page) { replyHandler($0, nil) }
        case "file":
            guard let page = (view as? PageWebView)?.owner else { return replyHandler(nil, nil) }
            host.askForFile(from: page) { replyHandler($0, nil) }
        case "store":
            guard let page = (view as? PageWebView)?.owner else { return replyHandler(nil, nil) }
            host.addFromStore(body["text"] as? String ?? "", from: page) { replyHandler($0, nil) }
        case "check":
            guard let page = (view as? PageWebView)?.owner else { return replyHandler(nil, nil) }
            host.checkForUpdates(from: page) { replyHandler($0, nil) }
        case "update":
            guard let page = (view as? PageWebView)?.owner else { return replyHandler(nil, nil) }
            host.update(id, from: page) { replyHandler($0, nil) }
        case "keep":
            guard Self.user(view) != nil else { return replyHandler(Self.failed("Only you can keep a version."), nil) }
            HushPage.extensionUpdateKept(id)
            replyHandler(["ok": true], nil)
        case "developer":
            guard let on = body["on"] as? Bool, Self.user(view) != nil else { return replyHandler(Self.failed("Only you can change Developer options."), nil) }
            HushPage.extensionDeveloperSet(on)
            replyHandler(["ok": true], nil)
        case "reload":
            guard Self.user(view) != nil, host.holds(id) else { return replyHandler(Self.failed("This extension isn't in this Space."), nil) }
            guard !host.isOff(id) else { return replyHandler(Self.failed("Turn it on to reload it."), nil) }
            Task { @MainActor in
                replyHandler(await host.reload(id) ? ["ok": true] : Self.failed("Hush couldn't load that folder again."), nil)
            }
        case "options":
            guard let page = (view as? PageWebView)?.owner else { return replyHandler(false, nil) }
            replyHandler(host.openOptions(id, from: page), nil)
        case "private":
            guard let on = body["on"] as? Bool, host.holds(id) else { return replyHandler(Self.failed("This extension isn't in this Space."), nil) }
            guard Self.user(view) != nil else { return replyHandler(Self.failed("Only you can change where an extension runs."), nil) }
            replyHandler(host.setPrivate(id, on) ? ["ok": true] : Self.failed("This extension isn't in this Space."), nil)
        case "toggle":
            guard let on = body["on"] as? Bool, host.holds(id) else { return replyHandler(Self.failed("This extension isn't in this Space."), nil) }
            guard Self.user(view) != nil else { return replyHandler(Self.failed("Only you can turn an extension on or off."), nil) }
            Task { @MainActor in
                let done = await host.setOn(id, on)
                replyHandler(done ? ["ok": true] : Self.failed("Hush couldn't turn \(host.name(of: id) ?? "it") on."), nil)
            }
        case "pin":
            guard let on = body["on"] as? Bool, host.holds(id) else { return replyHandler(Self.failed("This extension isn't in this Space."), nil) }
            guard Self.user(view) != nil else { return replyHandler(Self.failed("Only you can pin an extension."), nil) }
            if on { host.pin(id) } else { host.unpin(id) }
            replyHandler(["ok": true], nil)
        case "detail":
            guard let page = (view as? PageWebView)?.owner, host.holds(id) else { return replyHandler(Self.failed("This extension isn't in this Space."), nil) }
            replyHandler(host.detail(id, on: page), nil)
        case "group":
            guard let page = Self.user(view), let space = body["space"] as? String, let on = body["on"] as? Bool else {
                return replyHandler(Self.failed("Only you can change which Spaces have an extension."), nil)
            }
            HushPage.extensionSwitched(page, id, space, on) { note in replyHandler(note.map { Self.failed($0) } ?? ["ok": true], nil) }
        case "later":
            guard let page = Self.user(view), let on = body["on"] as? Bool else {
                return replyHandler(Self.failed("Only you can change which Spaces get an extension."), nil)
            }
            replyHandler(HushPage.extensionLaterSet(page, id, on).map { Self.failed($0) } ?? ["ok": true], nil)
        default:
            replyHandler(nil, "unknown verb")
        }
    }

    private static func spacesLine(of id: String, for page: HushPage) -> String? {
        let groups = HushPage.extensionSpaces(page, id).spaces.compactMap { line -> (names: [String], on: Bool)? in
            guard let names = line["names"] as? [String], let on = line["on"] as? Bool else { return nil }
            return (names, on)
        }
        return ExtensionWhere.text(groups)
    }

    private static func failed(_ note: String) -> [String: Any] { ["ok": false, "note": note] }

    // Claude can press a button in a lent tab, so only a tab in the user's own hands changes what an extension does.
    private static func user(_ view: WKWebView) -> HushPage? {
        guard let page = (view as? PageWebView)?.owner, page.permissions != nil, !page.lent else { return nil }
        return page
    }

    private static func status(_ line: UpdateLine) -> [String: Any] {
        switch line {
        case .never: ["state": "never"]
        case .current(let date): ["state": "current", "checked": date.timeIntervalSince1970]
        case .waiting(let count): ["state": "waiting", "waiting": count]
        case .failed: ["state": "failed"]
        }
    }

}

extension ProfileExtensions {
    func detail(_ id: String, on page: HushPage) -> [String: Any] {
        let version = version(of: id) ?? ""
        let waiting = HushPage.waitingUpdates()[id].flatMap { ChromeVersion.newer($0, than: version) ? $0 : nil }
        let spaces = HushPage.extensionSpaces(page, id)
        let copy = packedCopies(includingOff: true).first { $0.id == id }
        var found: [String: Any] = [
            "ok": true, "version": version, "lines": capabilities(of: id), "limits": installed().first { $0.id == id }?.limits ?? [],
            "spaces": spaces.spaces, "later": spaces.later, "pinned": isPinned(id), "shortcut": shortcut(of: id),
            "options": context(id)?.optionsPageURL != nil, "manifest": Int(parsedExtension(id)?.manifestVersion ?? 0),
            "store": copy?.fromStore == true ? "https://chromewebstore.google.com/detail/\(id)" : NSNull(),
            "added": waiting == nil ? NSNull() : HushPage.waitingAdds()[id] ?? [], "missed": missedCalls(of: id),
        ]
        if copy == nil, let folder = path(of: id) { found["folder"] = folder }
        return found
    }

    // An unpacked folder is read again by turning the extension off and on, so a change in the folder shows with no relaunch.
    func reload(_ id: String) async -> Bool {
        guard holds(id), !packedCopies(includingOff: true).contains(where: { $0.id == id }) else { return false }
        if context(id) != nil, !(await setOn(id, false)) { return false }
        return await setOn(id, true)
    }

    func hasOptions(_ id: String) -> Bool { context(id)?.optionsPageURL != nil }

    func openOptions(_ id: String, from page: HushPage) -> Bool {
        guard let options = context(id)?.optionsPageURL else { return false }
        let asked = browser(of: page)
        Task { @MainActor [self, weak page] in
            guard let target = await home(for: options, of: id, asked: asked) else { return }
            open(options, in: target, foreground: true, opener: target === asked ? page : nil)
        }
        return true
    }

    func granted(_ id: String) -> [String] {
        let hidden = hiddenPermissions(of: id)
        return context(id)?.currentPermissions.map(\.rawValue).filter { !hidden.contains($0) }.sorted() ?? []
    }

    // Only the user picks a folder, so a page with no prompt of its own, like a task's, gets no panel.
    func askToLoad(from page: HushPage, done: @escaping ([String: Any]?) -> Void) {
        guard page.permissions != nil, let window = page.hostView.window, window.attachedSheet == nil else { return done(nil) }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the folder that holds the extension's manifest.json"
        panel.prompt = "Load"
        panel.beginSheetModal(for: window) { [weak self, weak page] response in
            guard response == .OK, let folder = panel.urls.first?.standardizedFileURL.path, let self else { return done(["ok": true]) }
            Task {
                let made = await self.install(folder: folder)
                guard made.ok else {
                    return done(["ok": false, "note": "No extension was loaded. That folder has no manifest.json that Hush can read."])
                }
                if let page, let name = self.name(of: made.id) { HushPage.extensionLoaded(page, made.id, name, folder) }
                done(["ok": true, "id": made.id])
            }
        }
    }

    // The user's pick is the only check a packed file gets, so a page with no prompt of its own, like a task's, gets no panel.
    func askForFile(from page: HushPage, done: @escaping ([String: Any]?) -> Void) {
        guard page.permissions != nil, let window = page.hostView.window, window.attachedSheet == nil else { return done(nil) }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["crx", "zip"].compactMap { UTType(filenameExtension: $0) }
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose an extension's .crx or .zip file"
        panel.prompt = "Install"
        panel.beginSheetModal(for: window) { [weak page] response in
            guard response == .OK, let file = panel.urls.first?.path, let page else { return done(["ok": true]) }
            HushPage.extensionFilePicked(page, file) { failure in
                done(failure.map { ["ok": false, "note": "\($0.said). Nothing was added."] } ?? ["ok": true])
            }
        }
    }

    // The user's answer in the prompt is the only check the store's file gets, so a page with no prompt of its own, like a task's, starts no download.
    func addFromStore(_ text: String, from page: HushPage, done: @escaping ([String: Any]?) -> Void) {
        guard page.permissions != nil else { return done(nil) }
        HushPage.extensionStoreAsked(page, text) { failure in
            done(failure.map { ["ok": false, "note": "\($0.said). Nothing was added."] } ?? ["ok": true])
        }
    }

    // Claude can press a button in a lent tab, so only a tab in the user's own hands asks the store.
    func checkForUpdates(from page: HushPage, done: @escaping ([String: Any]?) -> Void) {
        guard page.permissions != nil else { return done(nil) }
        HushPage.extensionCheckAsked(page) { failure in
            done(failure.map { ["ok": false, "note": "Hush couldn't check for updates. \($0.said)."] } ?? ["ok": true])
        }
    }

    func update(_ id: String, from page: HushPage, done: @escaping ([String: Any]?) -> Void) {
        guard page.permissions != nil else { return done(nil) }
        guard !page.profile.isPrivate else { return done(["ok": false, "note": "A private window can't update an extension."]) }
        HushPage.extensionUpdateAsked(page, id) { failure in
            done(failure.map { ["ok": false, "note": "No update was installed. \($0.said)."] } ?? ["ok": true])
        }
    }

    // A removal takes the extension and its data out of every Space, and the Spaces on this profile are named since they lose it with no further step.
    // An update's record leaves the list while its new version loads, so the ask can take the name the list still shows.
    func askToRemove(_ id: String, shown: String?, on page: HushPage, done: @escaping (Bool) -> Void) {
        guard holds(id), let name = name(of: id) ?? shown else { return done(false) }
        let others = HushPage.sharingSpaces(page)
        var note = others.isEmpty ? [] : others.count == 1
            ? ["\(others[0]) shares this Space's profile, so it loses the extension too"]
            : ["\(Prose.and(others)) share this Space's profile, so they lose the extension too"]
        if HushPage.offersAllSpaces(page, .remove, id) { note.append("It leaves every Space.") }
        note.append("Its data is deleted.")
        page.askAboutExtension(name, kinds: note, verb: .remove) { [weak self, weak page] yes, _ in
            if yes {
                self?.uninstall(id)
                if let page { HushPage.extensionAnswered(page, .remove, id, name, true) }
            }
            done(yes)
        }
    }
}

extension HushPage {
    private static let extensionAsks = NSHashTable<HushPage>.weakObjects()

    // Only the user adds, removes or grants an extension, so a page with no prompt (an agent page) is always turned down.
    func askAboutExtension(_ name: String, kinds: [String], verb: ExtensionVerb, allSpaces: Bool = false,
                           limits: [String] = [], under: CGRect? = nil, completion: @escaping (_ yes: Bool, _ everywhere: Bool) -> Void) {
        // An update's own lines name its id and version, so the ask's lines leave its name out.
        let what = verb == .update ? verb.rawValue : "\(verb.rawValue) \(name)"
        guard let permissions else {
            Log.line("extension ask to \(what) turned down on a page with no prompt")
            completion(false, false)
            onRefused?(.extensionAsk(name))
            return
        }
        guard !Self.extensionAsks.contains(self), appLink == nil else {
            Log.line("extension ask to \(what) turned down while another ask waits")
            return completion(false, false)
        }
        Log.line("extension ask: \(what)")
        Self.extensionAsks.add(self)
        let site = url?.site ?? ""
        let question = PermissionAsk(site: site, kinds: kinds, extensionName: name, verb: verb, everywhere: allSpaces ? verb == .add : nil,
                                     limits: limits, under: under)
        permissions.ask(question, from: self) { [weak self] answer in
            guard let self, Self.extensionAsks.contains(self) else { return }
            Self.extensionAsks.remove(self)
            let done = switch verb {
            case .add: "added"
            case .remove: "removed"
            case .grant: "granted"
            case .update: "updated"
            }
            let yes = answer == .allow || answer == .everywhere
            if verb != .update { Log.line("extension \(yes ? done : "not " + done)\(answer == .everywhere ? " in all Spaces" : ""): \(name)") }
            completion(yes, answer == .everywhere)
        }
    }
}
