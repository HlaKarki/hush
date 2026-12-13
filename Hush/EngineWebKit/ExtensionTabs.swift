import AppKit
import HushCore
import WebKit

extension HushBrowser: WKWebExtensionWindow {
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { pages }

    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        ProfileExtensions.host(of: context.webExtensionController)?.active(in: self)
    }

    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { isPopup ? .popup : .normal }

    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { .normal }

    func isPrivate(for context: WKWebExtensionContext) -> Bool { profile.isPrivate }

    func frame(for context: WKWebExtensionContext) -> CGRect { window?.frame ?? .null }

    // WebKit does nothing for a window the app can't close and answers the extension "not implemented", so a Space's window is refused here.
    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard isPopup else { return completionHandler(PageError("Hush has one window per profile and doesn't close it")) }
        close()
        completionHandler(nil)
    }

    // A test window sits on no screen, so the first screen stands in and an extension still gets a size.
    func screenFrame(for context: WKWebExtensionContext) -> CGRect {
        (window?.screen ?? NSScreen.screens.first)?.frame ?? .null
    }
}

extension HushPage: WKWebExtensionTab {
    private func host(_ context: WKWebExtensionContext) -> ProfileExtensions? {
        ProfileExtensions.host(of: context.webExtensionController)
    }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { host(context)?.browser(of: self) }

    func indexInWindow(for context: WKWebExtensionContext) -> Int {
        host(context)?.browser(of: self)?.pages.firstIndex { $0 === self } ?? NSNotFound
    }

    // WebKit takes a tab's view only when the view was made on this controller, so a view from before a swap stays out.
    func webView(for context: WKWebExtensionContext) -> WKWebView? {
        guard let web, web.configuration.webExtensionController === context.webExtensionController else { return nil }
        return web
    }

    func title(for context: WKWebExtensionContext) -> String? { title }

    func url(for context: WKWebExtensionContext) -> URL? { url }

    func isSelected(for context: WKWebExtensionContext) -> Bool {
        guard let host = host(context), let browser = host.browser(of: self) else { return false }
        return host.active(in: browser) === self
    }

    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !isLoading }

    func size(for context: WKWebExtensionContext) -> CGSize {
        screen.map { CGSize(width: $0.size.width, height: $0.size.height) } ?? hostView.bounds.size
    }

    func zoomFactor(for context: WKWebExtensionContext) -> Double { Double(zoomFactor) }

    // Without this WebKit sets the web view's pageZoom itself, so the badge, the profile's per-host zoom and the other tabs would stop following it.
    func setZoomFactor(_ zoomFactor: Double, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        setZoom(min(max(zoomFactor, ZoomSteps.all[0]), ZoomSteps.all[ZoomSteps.all.count - 1]))
        completionHandler(nil)
    }

    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        close()
        completionHandler(nil)
    }

    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        load(url)
        completionHandler(nil)
    }

    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        reload(bypassingCache: fromOrigin)
        completionHandler(nil)
    }

    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        goBack()
        completionHandler(nil)
    }

    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        goForward()
        completionHandler(nil)
    }
}
