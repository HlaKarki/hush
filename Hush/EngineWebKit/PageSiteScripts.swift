import AppKit
import HushCore
import os
import WebKit

// An element Zap can hide: a selector that finds only it, and its box in page view points from the top left.
struct PageElement: Equatable {
    let selector: String
    let rect: CGRect
}

extension HushPage {
    static var siteCSS: (String) -> String? = { _ in nil }
    static var siteJS: (String) -> String? = { _ in nil }
    static var openPrivately: (URL, HushPage) -> Void = { _, _ in }
    static var offersAllSpaces: (HushPage, ExtensionVerb, _ id: String) -> Bool = { _, _, _ in false }
    static var sharingSpaces: (HushPage) -> [String] = { _ in [] }
    static var extensionAnswered: (HushPage, ExtensionVerb, _ id: String, _ name: String, _ everywhere: Bool) -> Void = { _, _, _, _, _ in }
    static var extensionLoaded: (HushPage, _ id: String, _ name: String, _ folder: String) -> Void = { _, _, _, _ in }
    static var extensionFilePicked: (HushPage, _ path: String, _ done: @escaping (PackedFailure?) -> Void) -> Void = { _, _, done in done(.unsupported) }
    static var extensionStoreAsked: (HushPage, _ text: String, _ done: @escaping (StoreFailure?) -> Void) -> Void = { _, _, done in done(.file(.unsupported)) }
    static var extensionUpdateAsked: (HushPage, _ id: String, _ done: @escaping (StoreFailure?) -> Void) -> Void = { _, _, done in done(.file(.unsupported)) }
    static var extensionCheckAsked: (HushPage, _ done: @escaping (StoreFailure?) -> Void) -> Void = { _, done in done(.file(.unsupported)) }
    // The store's version of each extension whose update waits for the user's yes.
    static var waitingUpdates: () -> [String: String] = { [:] }
    // What each waiting update asks for beyond what the extension holds.
    static var waitingAdds: () -> [String: [String]] = { [:] }
    static var updateLine: () -> UpdateLine = { .never }
    static var extensionsDeveloper: () -> Bool = { false }
    static var extensionSpaces: (HushPage, _ id: String) -> (spaces: [[String: Any]], later: Bool) = { _, _ in ([], false) }
    static var extensionSwitched: (HushPage, _ id: String, _ space: String, _ on: Bool, _ done: @escaping (String?) -> Void) -> Void = { _, _, _, _, done in
        done("Hush can't change that Space.")
    }
    static var extensionDeveloperSet: (_ on: Bool) -> Void = { _ in }
    static var extensionUpdateKept: (_ id: String) -> Void = { _ in }
    static var extensionSpaceName: (HushPage) -> String = { _ in "" }
    static var storeHome: () -> URL = { StoreEndpoint().home }
    static var extensionLaterSet: (HushPage, _ id: String, _ on: Bool) -> String? = { _, _, _ in "Hush can't change that." }
    static var printFailed: (HushPage, _ reason: String) -> Void = { _, _ in }

    private var zapHost: String? {
        guard let url, url.scheme == "http" || url.scheme == "https" else { return nil }
        return url.host()
    }

    // A constructed sheet skips the page's CSP, which can block a <style> element Hush would add.
    func applySiteCSS() {
        guard let web, let host = zapHost else { return }
        let css = Self.siteCSS(host)
        guard css != nil || siteSheet else { return }
        siteSheet = css != nil
        web.callQuietly(Self.siteScript, arguments: ["text": css ?? NSNull()], in: nil, in: .defaultClient)
    }

    private static let siteScript = """
        \(PageDOM.script)
        const key = Symbol.for("hush.site");
        const sheets = [...dom.get(document, "adoptedStyleSheets")];
        let sheet = document[key];
        if (text === null) {
          if (sheet) dom.set(document, "adoptedStyleSheets", sheets.filter(s => s !== sheet));
          return "cleared";
        }
        if (!sheet) sheet = document[key] = new CSSStyleSheet();
        sheet.replaceSync(text);
        if (!sheets.includes(sheet)) dom.set(document, "adoptedStyleSheets", [...sheets, sheet]);
        return "applied";
        """

    // The async function lets the user's code await, and the last line hands WebKit a plain value instead of a promise.
    // WebKit finishes a load again when a page comes back from its back and forward cache, so the mark keeps one run per document.
    func runSiteScript() {
        guard let web, let host = zapHost, let js = Self.siteJS(host), let site = ZapList.site(host) else { return }
        let script = "if (!document[Symbol.for(\"hush.boosted\")]) { document[Symbol.for(\"hush.boosted\")] = true;\n(async () => {\n" + js
            + "\n})().catch(error => console.error(\"Hush Boost:\", error)); }\ntrue"
        web.runQuietly(script, in: nil, in: .defaultClient) { [profile] result in
            if case .failure(let error) = result { Log.line("boost script failed on \(profile.logged(site)): \(error.localizedDescription)") }
        }
    }

    func elementChain(at point: CGPoint) async -> [PageElement] {
        guard zapHost != nil else { return [] }
        let zoom = max(zoom, 0.01)
        let off = shownOffset
        guard let reply = await javascript(Self.elementProbe, ["x": (point.x + off.x) / zoom, "y": (point.y + off.y) / zoom]), let found = Self.parsed(reply) as? [[String: Any]] else { return [] }
        return found.compactMap { entry in
            guard let selector = entry["selector"] as? String, !selector.isEmpty,
                  let x = entry["x"] as? Double, let y = entry["y"] as? Double,
                  let w = entry["w"] as? Double, let h = entry["h"] as? Double else { return nil }
            return PageElement(selector: selector, rect: CGRect(x: x * zoom - off.x, y: y * zoom - off.y, width: w * zoom, height: h * zoom))
        }
    }

    private static let elementProbe = """
        \(PageDOM.script)
        const hit = dom.call(document, "elementFromPoint", x, y);
        const body = dom.get(document, "body"), html = dom.get(document, "documentElement");
        const top = node => !node || node === body || node === html;
        if (top(hit)) return null;
        const only = sel => { try { return dom.call(document, "querySelectorAll", sel).length === 1 } catch { return false } };
        const path = el => {
          const parts = [];
          for (let node = el; !top(node); node = dom.get(node, "parentElement")) {
            const id = dom.get(node, "id"), kind = dom.get(node, "localName");
            if (id && only("#" + CSS.escape(id))) { parts.unshift("#" + CSS.escape(id)); break }
            let n = 1;
            for (let sib = dom.get(node, "previousElementSibling"); sib; sib = dom.get(sib, "previousElementSibling")) if (dom.get(sib, "localName") === kind) n++;
            parts.unshift(CSS.escape(kind) + ":nth-of-type(" + n + ")");
          }
          if (!parts[0].startsWith("#")) parts.unshift("body");
          const selector = parts.join(" > ");
          return dom.call(document, "querySelector", selector) === el ? selector : null;
        };
        const chain = [];
        for (let node = hit; !top(node) && chain.length < 8; node = dom.get(node, "parentElement")) {
          const selector = path(node);
          if (!selector) break;
          const r = dom.call(node, "getBoundingClientRect");
          chain.push({ selector, x: r.x, y: r.y, w: r.width, h: r.height });
        }
        return JSON.stringify(chain);
        """

    // callAsyncJavaScript answers a turn after the code settles, behind any dialog the code queued, so the code posts its answer
    // as a script message, which WebKit sends at once. A page held by a dialog or a hang never answers, so the wait ends at 10 s.
    func evaluate(asyncBody body: String) async throws -> String? {
        if pendingCommit { await untilCommitted(within: 5) }
        guard let web else { throw PageError("the page is asleep") }
        Self.evals += 1
        let id = Self.evals
        let script = """
            (async () => {
              let answer;
              try { answer = { id: \(id), ok: true, value: await (async () => {\n\(body)\n})() }; }
              catch (error) { answer = { id: \(id), ok: false, error: String(error && error.message || error) }; }
              window.webkit.messageHandlers.\(PageMessages.eval).postMessage(answer);
            })();
            """
        return try await withCheckedThrowingContinuation { continuation in
            Self.evalWaiters[id] = { continuation.resume(with: $0) }
            web.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
                if case .failure(let error) = result {
                    let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
                    Self.evalWaiters.removeValue(forKey: id)?(.failure(PageError(message)))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                Self.evalWaiters.removeValue(forKey: id)?(.failure(PageError("the page gave no answer within 10 s")))
            }
        }
    }

    private static var evals = 0
    private static var evalWaiters: [Int: (Result<String?, Error>) -> Void] = [:]

    static func addEvalAnswers(to configuration: WKWebViewConfiguration) {
        configuration.userContentController.add(PageMessages.shared, contentWorld: .page, name: PageMessages.eval)
    }

    static func evalAnswered(_ body: Any) {
        guard let answer = body as? [String: Any], let id = (answer["id"] as? NSNumber)?.intValue,
              let finish = evalWaiters.removeValue(forKey: id) else { return }
        if answer["ok"] as? Bool == true {
            finish(.success(answer["value"] as? String))
        } else {
            finish(.failure(PageError(answer["error"] as? String ?? "the code threw")))
        }
    }

    private func untilCommitted(within seconds: TimeInterval) async {
        let timer = DispatchWorkItem { [weak self] in self?.commitSettled() }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timer)
        await withCheckedContinuation { commitWaiters.append($0) }
        timer.cancel()
    }

    func commitSettled() {
        pendingCommit = false
        let waiters = commitWaiters
        commitWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    // A page that hangs never answers, so the wait gives up after 2 s.
    private func javascript(_ body: String, _ arguments: [String: Any]) async -> String? {
        guard let web else { return nil }
        return await Race.first(within: 2, else: { nil as String? }, { done in
            web.callQuietly(body, arguments: arguments, in: nil, in: .defaultClient) { result in
                if case .success(let value) = result { done(value as? String) } else { done(nil) }
            }
        })
    }

    private static func parsed(_ reply: String) -> Any? {
        guard let value = try? JSONSerialization.jsonObject(with: Data(reply.utf8), options: .fragmentsAllowed) else { return nil }
        if let text = value as? String { return parsed(text) }
        return value
    }
}

struct PageError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
