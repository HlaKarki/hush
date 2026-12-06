import AppKit
import WebKit

// One hidden page of an extension, in a view no window holds, for chrome.offscreen and the worker's sockets.
@MainActor
final class FacePage: NSObject, WKNavigationDelegate {
    let url: URL
    let view: WKWebView
    // A loaded page's process can still end, so its owner hears that and drops what the page held.
    var onGone: (() -> Void)?
    private var loaded: ((Error?) -> Void)?

    init(configuration: WKWebViewConfiguration, url: URL, loaded: @escaping (Error?) -> Void) {
        self.url = url
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        self.loaded = loaded
        super.init()
        view.navigationDelegate = self
        view.load(URLRequest(url: url))
    }

    func close() {
        onGone = nil
        finish(FaceError("the page closed before it loaded"))
        view.navigationDelegate = nil
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
    }

    // The resetting kill leaves the view able to load again, so the page reports its end as a crash does.
    static func kill(_ view: WKWebView) -> Bool {
        guard WebKitSPI.killProcessAndReset.present else { return false }
        WebKitSPI.killProcessAndReset.call(view)
        return true
    }

    private func finish(_ error: Error?) {
        guard let done = loaded else { return }
        loaded = nil
        done(error)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(nil) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(error) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { finish(error) }

    // A hidden page has no tab to show a crash in, so it ends as if closed and the extension makes it again.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The owner lets go of the page from inside WebKit's call, so the view lives on until the next turn.
        DispatchQueue.main.async { withExtendedLifetime(self) {} }
        let gone = onGone
        onGone = nil
        finish(FaceError("the page's process ended"))
        gone?()
    }
}

// WebKit hands a native reply's error to the extension as its errorDescription, so each answer the face refuses reads as Chrome's.
struct FaceError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

// The worker's sockets, run by WebKit's own WebSocket in a hidden page of the extension, since one in the worker freezes it.
@MainActor
final class FaceRelay: NSObject, WKScriptMessageHandler {
    static let world = WKContentWorld.world(name: "hush-face")
    private static let source: String? = Bundle.main.url(forResource: "ChromeFaceRelay", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    var onNews: ((Int, [String: Any]) -> Void)?
    // A relay whose page ended can't open another socket, so its owner makes a new one for the next.
    var onEnded: (() -> Void)?
    private var page: FacePage?
    private var live: Set<Int> = []
    private var ready = false
    private var waiting: [(String, [String: Any])] = []

    init?(configuration: WKWebViewConfiguration, url: URL) {
        guard let source = Self.source else {
            Log.line("FAIL webkit: no ChromeFaceRelay.js in the bundle")
            return nil
        }
        super.init()
        let own = WKUserContentController()
        own.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Self.world))
        own.add(Ear(self), contentWorld: Self.world, name: "hushFaceRelay")
        configuration.userContentController = own
        page = FacePage(configuration: configuration, url: url) { [weak self] error in self?.loaded(error) }
    }

    // A page that didn't load goes through here, so the owner closes its sockets and makes a new relay for the next.
    private func ended(_ line: String, closing: Bool) {
        guard let gone = page else { return }
        Log.line(line)
        page = nil
        ready = false
        waiting = []
        live = []
        if closing { gone.close() }
        // WebKit calls in from the page's own delegate, so the page lives on until the next turn.
        DispatchQueue.main.async { withExtendedLifetime(gone) {} }
        onEnded?()
    }

    private func drop(_ rid: Int) {
        live.remove(rid)
        onNews?(rid, ["type": "error"])
        onNews?(rid, ["type": "close", "code": 1006, "reason": "", "wasClean": false])
    }

    private func loaded(_ error: Error?) {
        guard error == nil else { return ended("webkit: a worker's socket page didn't load, so its sockets close", closing: true) }
        ready = true
        let asked = waiting
        waiting = []
        for (call, arguments) in asked { run(call, arguments) }
    }

    func open(_ rid: Int, url: String, protocols: [String]) {
        guard page != nil else { return drop(rid) }
        live.insert(rid)
        run("__relayOpen(rid, url, protocols)", ["rid": rid, "url": url, "protocols": protocols])
    }

    func send(_ rid: Int, text: String?, data: String?) {
        run("__relaySend(rid, text, data)", ["rid": rid, "text": text ?? NSNull(), "data": data ?? NSNull()])
    }

    func close(_ rid: Int, code: Int?, reason: String?) {
        run("__relayClose(rid, code, reason)", ["rid": rid, "code": code.map { $0 as Any } ?? NSNull(), "reason": reason ?? NSNull()])
    }

    var view: WKWebView? { page?.view }

    func kill() -> Bool { page.map { FacePage.kill($0.view) } ?? false }

    func end() {
        onNews = nil
        onEnded = nil
        waiting = []
        live = []
        page?.close()
        page = nil
    }

    private func run(_ call: String, _ arguments: [String: Any]) {
        guard ready else { return waiting.append((call, arguments)) }
        page?.view.callAsyncJavaScript(call, arguments: arguments, in: nil, in: Self.world) { result in
            if case .failure(let error) = result { Log.line("webkit: a worker's socket call failed: \((error as NSError).code)") }
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let news = message.body as? [String: Any], let rid = news["rid"] as? Int, live.contains(rid) else { return }
        if news["type"] as? String == "close" { live.remove(rid) }
        onNews?(rid, news)
    }
}

// A content controller keeps its handlers for as long as its view lives, so the relay hears through a weak link.
@MainActor
private final class Ear: NSObject, WKScriptMessageHandler {
    weak var relay: FaceRelay?
    init(_ relay: FaceRelay) { self.relay = relay }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        relay?.userContentController(userContentController, didReceive: message)
    }
}
