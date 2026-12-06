import AppKit
import HushCore
import Network
import WebKit

// WebKit has no view-source: pages, so Hush serves the scheme itself from a second fetch with the Space's cookies.
@MainActor
final class PageSource: NSObject, WKURLSchemeHandler {
    static let scheme = "view-source"
    static let shared = PageSource()
    private var fetches: [ObjectIdentifier: Fetch] = [:]

    private final class Fetch {
        var session: URLSession?
    }

    // WebKit raises for a scheme it serves itself, so the handler goes in only while WebKit has none.
    private static let webKitServes: Bool = {
        let serves = WKWebView.handlesURLScheme(scheme)
        if serves { Log.line("webkit: WebKit serves view-source itself, so Hush adds no handler") }
        return serves
    }()

    static func add(to configuration: WKWebViewConfiguration) {
        guard !webKitServes else { return }
        configuration.setURLSchemeHandler(shared, forURLScheme: scheme)
    }

    static func address(for page: URL) -> URL? {
        guard ["http", "https"].contains(page.scheme ?? "") else { return nil }
        return URL(string: "\(scheme):\(page.absoluteString)")
    }

    static func page(of address: URL) -> URL? {
        guard address.scheme == scheme, let page = URL(string: String(address.absoluteString.dropFirst(scheme.count + 1))),
              ["http", "https"].contains(page.scheme ?? ""), page.host() != nil else { return nil }
        return page
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        // A page's own fetch, image or frame on this scheme would read another site with the user's cookies, so only a tab's own document loads.
        guard let address = task.request.url, task.request.mainDocumentURL == address, let page = Self.page(of: address) else {
            return task.didFailWithError(URLError(.unsupportedURL))
        }
        let key = ObjectIdentifier(task)
        let fetch = Fetch()
        fetches[key] = fetch
        let store = webView.configuration.websiteDataStore
        store.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self, fetches[key] === fetch else { return }
            let conf = URLSessionConfiguration.ephemeral
            conf.proxyConfigurations = store.proxyConfigurations
            conf.timeoutIntervalForRequest = 30
            for cookie in cookies { conf.httpCookieStorage?.setCookie(cookie) }
            let session = URLSession(configuration: conf)
            fetch.session = session
            var request = URLRequest(url: page)
            // The ephemeral session would send CFNetwork's agent with the app's name, so the source fetch sends the page's own.
            if let agent = HushPage.pageAgent { request.setValue(agent, forHTTPHeaderField: "User-Agent") }
            session.dataTask(with: request) { data, response, error in
                DispatchQueue.main.async {
                    session.finishTasksAndInvalidate()
                    // WebKit raises when a stopped task hears anything more, so an answer after the stop is dropped.
                    guard self.fetches[key] === fetch else { return }
                    self.fetches[key] = nil
                    let text = data.map { Self.text($0, named: response?.textEncodingName) }
                    let html = Data(Self.document(for: page, source: text, failure: error?.localizedDescription).utf8)
                    task.didReceive(URLResponse(url: address, mimeType: "text/html", expectedContentLength: html.count, textEncodingName: "utf-8"))
                    task.didReceive(html)
                    task.didFinish()
                }
            }.resume()
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        fetches.removeValue(forKey: ObjectIdentifier(task))?.session?.invalidateAndCancel()
    }

    private static func text(_ data: Data, named encoding: String?) -> String {
        if let encoding {
            let known = CFStringConvertIANACharSetNameToEncoding(encoding as CFString)
            if known != kCFStringEncodingInvalidId,
               let text = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(known))) { return text }
        }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    // Chromium titles a source tab with its address and leaves out http://.
    static func title(for page: URL) -> String {
        let shown = page.absoluteString
        return "\(scheme):" + (shown.hasPrefix("http://") ? String(shown.dropFirst("http://".count)) : shown)
    }

    private static func document(for page: URL, source: String?, failure: String?) -> String {
        let lines = source.map { $0.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") }
        // Chromium's source page has a Line wrap box, off by default, and a checked box wraps through :has with no script.
        let body = lines.map { #"<label class="wrap"><input type="checkbox" id="wrap">Line wrap</label><ol>"# + $0.map { "<li>\(HTML.escape($0))</li>" }.joined() + "</ol>" }
            ?? "<p>Hush couldn't load this page's source. \(HTML.escape(failure ?? ""))</p>"
        return """
            <!doctype html><meta charset="utf-8"><meta name="color-scheme" content="light dark"><title>\(HTML.escape(title(for: page)))</title>
            <style>
            body { margin: 0; font: 12px/1.5 ui-monospace, Menlo, monospace; }
            p { margin: 16px; font: 13px -apple-system; }
            ol { margin: 0; padding: 8px 8px 8px 0; list-style: none; counter-reset: line; }
            .wrap { display: inline-flex; align-items: center; gap: 4px; margin: 8px 0 0 5.5em; font: 12px -apple-system; }
            li { counter-increment: line; position: relative; min-height: 1.5em; padding-left: 5.5em; white-space: pre; }
            body:has(#wrap:checked) li { white-space: pre-wrap; overflow-wrap: anywhere; }
            li::before { content: counter(line); position: absolute; left: 0; width: 4.5em; text-align: right; opacity: 0.45; -webkit-user-select: none; }
            </style>\(body)
            """
    }
}
