import WebKit

// WebKit holds a hidden page's location ask until the page shows, so a page Claude has, which may never show, denies the call in the page itself.
@MainActor
final class LocationDeny: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = LocationDeny()
    private static let name = "hushLocationDenied"
    private let prepared = ControllerOnce()

    // The page can change hands at any time, so each call asks Hush who has it now.
    private static let script = """
        (() => {
          const hush = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(name);
          if (!navigator.geolocation || !hush) return;
          const proto = Object.getPrototypeOf(navigator.geolocation);
          const { getCurrentPosition, watchPosition, clearWatch } = proto;
          const deny = failure => {
            const error = Object.create(GeolocationPositionError.prototype, {
              code: { value: 1, enumerable: true }, message: { value: "User denied Geolocation", enumerable: true } });
            if (typeof failure === "function") setTimeout(() => failure(error), 0);
            else if (failure && typeof failure.handleEvent === "function") setTimeout(() => failure.handleEvent(error), 0);
          };
          const ask = (run, failure) => hush.postMessage(null).then(users => users ? run() : deny(failure), () => deny(failure));
          const watches = new Map();
          let last = 0;
          proto.getCurrentPosition = function (success, failure, options) {
            ask(() => getCurrentPosition.call(this, success, failure, options), failure);
          };
          proto.watchPosition = function (success, failure, options) {
            const id = ++last;
            watches.set(id, 0);
            ask(() => { if (watches.has(id)) watches.set(id, watchPosition.call(this, success, failure, options)) }, failure);
            return id;
          };
          proto.clearWatch = function (id) {
            clearWatch.call(this, watches.get(id) || 0);
            watches.delete(id);
          };
        })()
        """

    func prepare(_ view: WKWebView) {
        let content = view.configuration.userContentController
        guard prepared.first(content) else { return }
        content.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        content.addScriptMessageHandler(self, contentWorld: .page, name: Self.name)
        view.runQuietly(Self.script, in: nil, in: .page) { _ in }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let page = (message.webView as? PageWebView)?.owner else { return replyHandler(false, nil) }
        let users = page.refuse == nil
        if !users { page.locationDenied(for: message.frameInfo.securityOrigin) }
        replyHandler(users, nil)
    }
}

extension HushPage {
    func locationDenied(for asking: WKSecurityOrigin) {
        guard let refuse else { return Log.line("location ask from a page nobody can answer for denied") }
        Log.line("location ask from a task's page denied")
        refuse(.permission(["location"], origin: asking.refused))
    }
}
