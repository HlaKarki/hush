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
        let html = Data(Self.document.utf8)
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
        switch verb {
        case "list":
            let waiting = HushPage.waitingUpdates()
            let rows = host.installed().map { item -> [String: Any] in
                let version = host.version(of: item.id) ?? ""
                let update = item.enabled ? waiting[item.id].flatMap { ChromeVersion.newer($0, than: version) ? $0 : nil } : nil
                return ["id": item.id, "name": item.name, "version": version, "update": update ?? NSNull(), "permissions": host.granted(item.id),
                        "options": host.context(item.id)?.optionsPageURL != nil, "summary": item.summary, "icon": host.iconURL(of: item.id) ?? NSNull(),
                        "on": item.enabled, "limited": item.limits, "inPrivate": item.inPrivate]
            }
            replyHandler(["rows": rows, "status": Self.status(HushPage.updateLine()), "developer": HushPage.extensionsDeveloper(),
                          "private": (view as? PageWebView)?.owner?.profile.isPrivate == true], nil)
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
        case "options":
            guard let page = (view as? PageWebView)?.owner, let options = host.context(id)?.optionsPageURL else { return replyHandler(false, nil) }
            page.openSeparately(options, foreground: true, opening: .tab)
            replyHandler(true, nil)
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

    private static let document = """
    <!doctype html>
    <html>
    <head>
    <meta charset="utf-8">
    <meta name="color-scheme" content="light dark">
    <title>Extensions</title>
    <style>
    body { font: 13px -apple-system, system-ui; margin: 56px auto 40px; max-width: 640px; padding: 0 20px; }
    header { display: flex; align-items: center; justify-content: space-between; gap: 12px; margin: 0 0 16px; }
    h1 { font-size: 20px; font-weight: 600; margin: 0; }
    #note { color: light-dark(#b3261e, #ff8a80); font-size: 12px; margin: 0 0 12px; }
    #note:empty { display: none; }
    .actions { display: flex; flex-wrap: wrap; justify-content: flex-end; gap: 8px; }
    .mark { color: light-dark(#0b57d0, #a8c7fa); font-size: 12px; font-weight: 600; }
    #store { margin: 0 0 12px; }
    #link { font: inherit; color: inherit; background: transparent; box-sizing: border-box; width: 100%; padding: 6px 8px; border-radius: 6px;
      border: 1px solid color-mix(in srgb, currentColor 25%, transparent); }
    #link:focus { outline: 2px solid AccentColor; outline-offset: -1px; }
    #link:disabled { opacity: 0.5; }
    .item { display: flex; align-items: center; gap: 12px; padding: 12px 0; border-top: 1px solid color-mix(in srgb, currentColor 15%, transparent); }
    .about { flex: 1; min-width: 0; }
    .name { font-weight: 600; }
    .more, .empty { opacity: 0.6; font-size: 12px; overflow-wrap: anywhere; }
    button { font: inherit; }
    </style>
    </head>
    <body>
    <header><h1>Extensions</h1><div class="actions" id="add"><button id="check">Check for Updates</button><button id="web">Add From Web Store</button><button id="file">Install From File</button><button id="load">Load Unpacked</button></div></header>
    <form id="store" hidden><input id="link" type="text" placeholder="Web Store link or extension ID" aria-label="Web Store link or extension ID" autocomplete="off" autocapitalize="off" spellcheck="false"></form>
    <div id="note" role="status"></div>
    <div id="list"></div>
    <script>
    const ask = message => window.webkit.messageHandlers.hushExtensions.postMessage(message);
    const only = new URLSearchParams(location.search).get("id");
    const line = (kind, text) => {
      const made = document.createElement("div");
      made.className = kind;
      made.textContent = text;
      return made;
    };
    async function draw() {
      const all = (await ask({ verb: "list" })).rows;
      const shown = only ? all.filter(item => item.id === only) : all;
      const list = document.getElementById("list");
      list.textContent = "";
      if (!shown.length) {
        list.append(line("empty", only ? "This extension isn't in this Space." : "No extensions in this Space."));
        return;
      }
      for (const item of shown) {
        const row = document.createElement("div");
        row.className = "item";
        row.dataset.extension = item.id;
        const about = document.createElement("div");
        about.className = "about";
        about.append(line("name", item.name));
        if (!item.on) about.append(line("mark", "Off"));
        if (item.update) about.append(line("mark", "Update Available"));
        about.append(line("more", item.id));
        if (item.version) about.append(line("more", item.update ? "Version " + item.version + ", and " + item.update + " needs your OK" : "Version " + item.version));
        if (item.permissions.length) about.append(line("more", "Can use " + item.permissions.join(", ")));
        const actions = document.createElement("div");
        actions.className = "actions";
        if (item.update) {
          const update = document.createElement("button");
          update.dataset.update = item.id;
          update.textContent = "Update";
          update.onclick = async () => {
            note.textContent = "";
            update.disabled = true;
            const made = await ask({ verb: "update", id: item.id }).catch(() => null);
            if (made && !made.ok) note.textContent = made.note;
            draw();
          };
          actions.append(update);
        }
        if (item.options) {
          const options = document.createElement("button");
          options.dataset.options = item.id;
          options.textContent = "Options";
          options.onclick = () => ask({ verb: "options", id: item.id });
          actions.append(options);
        }
        const remove = document.createElement("button");
        remove.dataset.remove = item.id;
        remove.textContent = "Remove";
        remove.onclick = () => ask({ verb: "remove", id: item.id, name: item.name }).then(draw);
        actions.append(remove);
        row.append(about, actions);
        list.append(row);
      }
    }
    const note = document.getElementById("note");
    document.getElementById("add").hidden = Boolean(only);
    for (const [id, verb] of [["load", "load"], ["file", "file"], ["check", "check"]]) {
      const button = document.getElementById(id);
      button.onclick = async () => {
        note.textContent = "";
        button.disabled = true;
        const made = await ask({ verb }).catch(() => null);
        button.disabled = false;
        if (made && !made.ok) note.textContent = made.note;
        draw();
      };
    }
    const web = document.getElementById("web"), store = document.getElementById("store"), link = document.getElementById("link");
    const shut = () => {
      store.hidden = true;
      link.value = "";
    };
    web.onclick = () => {
      if (!store.hidden) return shut();
      note.textContent = "";
      store.hidden = false;
      link.focus();
    };
    link.onkeydown = event => {
      if (event.key !== "Escape") return;
      shut();
      web.focus();
    };
    store.onsubmit = async event => {
      event.preventDefault();
      const text = link.value.trim();
      if (!text || link.disabled) return;
      note.textContent = "";
      link.disabled = web.disabled = true;
      const made = await ask({ verb: "store", text }).catch(() => null);
      link.disabled = web.disabled = false;
      if (made && !made.ok) {
        note.textContent = made.note;
        link.focus();
      } else {
        shut();
      }
      draw();
    };
    draw();
    addEventListener("focus", draw);
    </script>
    </body>
    </html>
    """
}

extension ProfileExtensions {
    // The page's one extension view: what it can do, what Hush lacks for it, and where it stands in each group of Spaces.
    func detail(_ id: String, on page: HushPage) -> [String: Any] {
        let version = version(of: id) ?? ""
        let waiting = HushPage.waitingUpdates()[id].flatMap { ChromeVersion.newer($0, than: version) ? $0 : nil }
        let spaces = HushPage.extensionSpaces(page, id)
        let copy = packedCopies(includingOff: true).first { $0.id == id }
        var found: [String: Any] = [
            "ok": true, "version": version, "lines": capabilities(of: id), "limits": installed().first { $0.id == id }?.limits ?? [],
            "spaces": spaces.spaces, "later": spaces.later, "pinned": isPinned(id), "shortcut": shortcut(of: id),
            "inPrivate": installed().first { $0.id == id }?.inPrivate ?? false, "options": context(id)?.optionsPageURL != nil,
            "store": copy?.fromStore == true ? "https://chromewebstore.google.com/detail/\(id)" : NSNull(),
            "added": waiting == nil ? NSNull() : HushPage.waitingAdds()[id] ?? [], "missed": [String](),
        ]
        if copy == nil, let folder = path(of: id) { found["folder"] = folder }
        return found
    }

    func granted(_ id: String) -> [String] {
        let hidden = hiddenPermissions(of: id)
        return context(id)?.currentPermissions.map(\.rawValue).filter { !hidden.contains($0) }.sorted() ?? []
    }

    // Only the user picks a folder, so a page with no prompt of its own, like a task's, gets no panel.
    func askToLoad(from page: HushPage, done: @escaping ([String: Any]?) -> Void) {
        guard page.permissions != nil, let window = page.hostView.window, window.attachedSheet == nil else { return done(nil) }
        guard keeps else { return done(["ok": false, "note": "A private window keeps no extensions."]) }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the folder that holds the extension's manifest.json"
        panel.prompt = "Load"
        panel.beginSheetModal(for: window) { [weak self, weak page] response in
            guard response == .OK, let folder = panel.urls.first?.standardizedFileURL.path, let self else { return done(nil) }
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
        guard keeps else { return done(["ok": false, "note": "A private window keeps no extensions."]) }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["crx", "zip"].compactMap { UTType(filenameExtension: $0) }
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose an extension's .crx or .zip file"
        panel.prompt = "Install"
        panel.beginSheetModal(for: window) { [weak page] response in
            guard response == .OK, let file = panel.urls.first?.path, let page else { return done(nil) }
            HushPage.extensionFilePicked(page, file) { failure in
                done(failure.map { ["ok": false, "note": "No extension was installed. \($0.said)."] } ?? ["ok": true])
            }
        }
    }

    // The user's answer in the prompt is the only check the store's file gets, so a page with no prompt of its own, like a task's, starts no download.
    func addFromStore(_ text: String, from page: HushPage, done: @escaping ([String: Any]?) -> Void) {
        guard page.permissions != nil else { return done(nil) }
        guard keeps else { return done(["ok": false, "note": "A private window keeps no extensions."]) }
        HushPage.extensionStoreAsked(page, text) { failure in
            done(failure.map { ["ok": false, "note": "No extension was installed. \($0.said)."] } ?? ["ok": true])
        }
    }

    // Claude can press a button in a lent tab, so only a tab in the user's own hands asks the store.
    func checkForUpdates(from page: HushPage, done: @escaping ([String: Any]?) -> Void) {
        guard page.permissions != nil else { return done(nil) }
        guard keeps else { return done(["ok": false, "note": "A private window keeps no extensions."]) }
        HushPage.extensionCheckAsked(page) { failure in
            done(failure.map { ["ok": false, "note": "Hush couldn't check for updates. \($0.said)."] } ?? ["ok": true])
        }
    }

    func update(_ id: String, from page: HushPage, done: @escaping ([String: Any]?) -> Void) {
        guard page.permissions != nil, keeps else { return done(nil) }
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
                           completion: @escaping (_ yes: Bool, _ everywhere: Bool) -> Void) {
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
        let question = PermissionAsk(site: site, kinds: kinds, extensionName: name, verb: verb, everywhere: allSpaces ? false : nil)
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
