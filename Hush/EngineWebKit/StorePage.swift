import AppKit
import HushCore
import WebKit

struct StoreView: Equatable {
    let title: String
    let acts: Bool
    let note: String?

    var body: [String: Any] {
        var body: [String: Any] = ["title": title, "acts": acts]
        if let note { body["note"] = note }
        return body
    }
}

// The script that renames the store's Add button runs in its own world on store pages only, so no other site hears the handler or sees the script.
@MainActor
final class StorePage: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = StorePage()
    static let world = WKContentWorld.world(name: "hush-store")
    private static let handler = "hushStore"

    private static let script: String? = Bundle.main.url(forResource: "StorePage", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    static func add(to configuration: WKWebViewConfiguration) {
        configuration.userContentController.addScriptMessageHandler(shared, contentWorld: world, name: handler)
    }

    // The store builds its page after the commit, so a script that runs while the document loads waits for it.
    static var start: String? {
        script.map { "(() => { \(PageDOM.script)\nconst run = () => {\n\($0)\n}; if (dom.get(document, 'readyState') === 'loading') dom.call(document, 'addEventListener', 'DOMContentLoaded', run, { once: true }); else run(); })();" }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, let view = message.webView as? PageWebView, let page = view.owner, HushPage.storePage(view.url),
              let body = message.body as? [String: Any], let verb = body["verb"] as? String,
              let id = body["id"] as? String, ExtensionID.isID(id) else {
            return replyHandler(nil, "not a store page")
        }
        switch verb {
        case "state":
            if !page.profile.isPrivate { Log.line("store page state: \(id)") }
            replyHandler(HushPage.storeState(page, id)?.body, nil)
        case "add":
            var box: CGRect?
            if let rect = body["rect"] as? [String: Any], let x = rect["x"] as? Double, let y = rect["y"] as? Double,
               let width = rect["width"] as? Double, let height = rect["height"] as? Double {
                let zoom = page.zoom
                box = CGRect(x: x * zoom, y: y * zoom, width: width * zoom, height: height * zoom)
            }
            if !page.profile.isPrivate { Log.line("store page add: \(id)") }
            // The rect is in the web view's own points and a screen size frame sits away from the host's corner, so the ask falls back to the card's corner.
            HushPage.storeAddClicked(page, id, page.screen == nil ? box : nil)
            replyHandler(nil, nil)
        default:
            replyHandler(nil, "unknown verb")
        }
    }
}

extension HushPage {
    static var storePage: (URL?) -> Bool = { _ in false }
    static var storeState: (HushPage, _ id: String) -> StoreView? = { _, _ in nil }
    static var storeLoaded: (HushPage) -> Void = { _ in }
    static var storeAddClicked: (HushPage, _ id: String, _ under: CGRect?) -> Void = { _, _, _ in }

    func storeCommitted() {
        guard let web, Self.storePage(web.url), let script = StorePage.start else { return }
        Self.storeLoaded(self)
        web.runQuietly(script, in: nil, in: StorePage.world)
    }

    func showStore(_ id: String, _ view: StoreView) {
        guard let web, Self.storePage(web.url), let data = try? JSONSerialization.data(withJSONObject: view.body),
              let json = String(data: data, encoding: .utf8) else { return }
        web.runQuietly("\(PageDOM.own("hushStore"))?.(\"\(id)\", \(json))", in: nil, in: StorePage.world)
    }
}
