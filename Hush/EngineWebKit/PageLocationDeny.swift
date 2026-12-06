import WebKit

// WebKit holds a hidden page's location ask until the page shows, so a task's page, which never shows, denies the call in the page itself.
@MainActor
final class LocationDeny: NSObject, WKScriptMessageHandler {
    static let shared = LocationDeny()
    private static let name = "hushLocationDenied"
    private let prepared = ControllerOnce()

    private static let script = """
        (() => {
          const told = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(name);
          if (!navigator.geolocation || !told) return;
          const deny = failure => {
            told.postMessage(null);
            const error = Object.create(GeolocationPositionError.prototype, {
              code: { value: 1, enumerable: true }, message: { value: "User denied Geolocation", enumerable: true } });
            if (typeof failure === "function") setTimeout(() => failure(error), 0);
            else if (failure && typeof failure.handleEvent === "function") setTimeout(() => failure.handleEvent(error), 0);
          };
          const proto = Object.getPrototypeOf(navigator.geolocation);
          proto.getCurrentPosition = function (success, failure) { deny(failure) };
          proto.watchPosition = function (success, failure) { deny(failure); return 0 };
        })()
        """

    func prepare(_ view: WKWebView) {
        let content = view.configuration.userContentController
        guard prepared.first(content) else { return }
        content.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        content.add(self, contentWorld: .page, name: Self.name)
        view.runQuietly(Self.script, in: nil, in: .page) { _ in }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let page = (message.webView as? PageWebView)?.owner else { return }
        page.locationDenied(for: message.frameInfo.securityOrigin)
    }
}

extension HushPage {
    func locationDenied(for asking: WKSecurityOrigin) {
        guard let onRefused else { return Log.line("location ask from a page with no task denied") }
        Log.line("location ask from a task's page denied")
        onRefused(.permission(["location"], origin: asking.refused))
    }
}
