import Foundation
import WebKit

// WebKit takes one handler per scheme on a configuration, so one handler serves every hush:// page and hands each request to its page.
@MainActor
final class OwnPages: NSObject, WKURLSchemeHandler {
    static let scheme = "hush"
    private let history: HistoryPage
    private let changelog = ChangelogPage()

    init(_ profile: HushProfile) { history = HistoryPage(profile) }

    static func add(to conf: WKWebViewConfiguration, profile: HushProfile) {
        conf.setURLSchemeHandler(profile.ownPages, forURLScheme: scheme)
    }

    // Old links and saved tabs can name these pages chrome://, so that name opens Hush's own page.
    static func own(_ url: URL?) -> URL? {
        guard let url else { return nil }
        if url.scheme == scheme { return url }
        guard url.scheme == "chrome", let host = url.host(), [HistoryPage.host, ExtensionsPage.host].contains(host),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = scheme
        return parts.url
    }

    static func renamed(_ url: URL?) -> Bool { url?.scheme != scheme && own(url) != nil }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        switch task.request.url?.host() {
        case ExtensionsPage.host: ExtensionsPage.shared.webView(webView, start: task)
        case HistoryPage.host: history.webView(webView, start: task)
        case ChangelogPage.host: changelog.webView(webView, start: task)
        // The tab shows Hush's page for an address it doesn't serve only when the error names that address.
        default: task.didFailWithError(URLError(.fileDoesNotExist, userInfo: task.request.url.map { [NSURLErrorFailingURLErrorKey: $0] } ?? [:]))
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        switch task.request.url?.host() {
        case ExtensionsPage.host: ExtensionsPage.shared.webView(webView, stop: task)
        case HistoryPage.host: history.webView(webView, stop: task)
        case ChangelogPage.host: break
        default: break
        }
    }
}

extension HushPage {
    func ownPage(for url: URL) -> URL {
        guard let own = OwnPages.own(url) else { return url }
        ownPageAsked = own
        return own
    }

    // A site's link or script could send a tab here and a task's page could read it, so only the shell's own load, a reload or a step in history opens the page.
    func opensOwnPage(_ action: WKNavigationAction) -> Bool {
        guard allows == nil, action.targetFrame?.isMainFrame ?? true else { return false }
        if action.navigationType == .backForward || action.navigationType == .reload { return true }
        // The list's own links and redirects move between its list and an extension's view, and no other page can start those.
        if let from = action.sourceFrame.request.url, let to = action.request.url, ExtensionsPage.shows(from), ExtensionsPage.shows(to), from.scheme == OwnPages.scheme { return true }
        defer { ownPageAsked = nil }
        return ownPageAsked == action.request.url
    }
}
