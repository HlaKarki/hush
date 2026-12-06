import AppKit
import WebKit

// A link into a Mac app that waits for the user's answer in the permission prompt.
@MainActor
final class AppLinkAsk {
    let link: URL
    let app: URL

    init(link: URL, app: URL) {
        self.link = link
        self.app = app
    }
}

extension HushPage {
    private static let ownSchemes: Set<String> = ["http", "https", "about", "data", "blob", "file", "javascript", PageSource.scheme, CertWarning.scheme,
                                                 OwnPages.scheme, "chrome", ProfileExtensions.scheme]

    // WebKit fails a link whose scheme it can't load, so Hush takes the ones a Mac app handles and asks the user first.
    func takesAppLink(_ action: WKNavigationAction) -> Bool {
        guard let link = action.request.url, let scheme = link.scheme?.lowercased(), !Self.ownSchemes.contains(scheme),
              !WKWebView.handlesURLScheme(scheme), let app = NSWorkspace.shared.urlForApplication(toOpen: link),
              app.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL else { return false }
        let shown = FileManager.default.displayName(atPath: app.path)
        let name = shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
        guard let permissions else {
            Log.line("app link from a task's page not opened")
            onRefused?(.externalApp(name))
            return true
        }
        guard appLink == nil, siteAsk == nil else {
            Log.line("app link dropped while another waits")
            return true
        }
        let clicked = action.navigationType == .linkActivated || action.userInitiated == true
        // A page could ask again and again from a script, so one ask per document comes with no click, as in Chromium.
        guard clicked || !appLinkAsked else {
            Log.line("app link with no click dropped")
            return true
        }
        appLinkAsked = true
        let origin = action.sourceFrame.securityOrigin
        let ask = AppLinkAsk(link: link, app: app)
        appLink = ask
        Log.line("app link waits for the user")
        permissions.ask(PermissionAsk(site: origin.host.isEmpty ? url?.site ?? "" : origin.site, kinds: [], app: name), from: self) { [weak self] reply in
            guard let self, appLink === ask else { return }
            appLink = nil
            guard reply == .allow else { return Log.line("app link not opened") }
            Log.line("app link opened")
            NSWorkspace.shared.open([ask.link], withApplicationAt: ask.app, configuration: NSWorkspace.OpenConfiguration())
        }
        return true
    }

    func dropAppLink() {
        guard appLink != nil else { return }
        appLink = nil
        Log.line("app link ask dropped")
        permissions?.dropAsk(from: self)
    }
}
