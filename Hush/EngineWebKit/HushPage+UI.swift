import AppKit
import HushCore
import os
import WebKit

extension HushPage: WKUIDelegate {
    // A target=_blank link or window.open lands here, and WebKit needs the new view built on its configuration.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if agentTurnsDown(action) { return nil }
        if let target = action.request.url, !["about", "data"].contains(target.scheme ?? ""), let allows, !allows(target) { return nil }
        if blocksPopup(action, window: Self.asksPopup(windowFeatures) ? windowFeatures : nil) { return nil }
        // A task's pages stay in the task's own window, so only a page of the user's gets a pop-up window.
        if !keepsPopupsInside, Self.asksPopup(windowFeatures) {
            let size = windowFeatures.width.flatMap { w in windowFeatures.height.map { NSSize(width: w.doubleValue, height: $0.doubleValue) } }
            guard let popup = makePopup?(configuration, size) else { return nil }
            Log.line("page opened a pop-up window on \(profile.logged(action.request.url?.host() ?? "a blank page"))")
            return popup.web
        }
        guard let page = makeOpened?(configuration) else { return nil }
        let flags = action.modifierFlags
        let target = action.request.url
        let peek = target.map { peeksLink?($0, flags.contains(.shift)) == true } ?? false
        let foreground = !flags.contains(.command) || flags.contains(.shift)
        Log.line("page opened \(profile.logged(target?.absoluteString ?? "a blank page"))")
        // WebKit loads the request into the returned view once this returns, so the shell hears of the page a turn later.
        DispatchQueue.main.async { [weak self] in
            self?.opened?(page, peek || foreground, self, peek ? .peek : .tab)
        }
        return page.web
    }

    // Chromium opens a window.open that names a size or turns a bar off as a pop-up window and any other as a tab, and
    // WebKit turns every bar the features leave out off once they name any.
    private static func asksPopup(_ features: WKWindowFeatures) -> Bool {
        let bars = [features.menuBarVisibility, features.statusBarVisibility, features.toolbarsVisibility, features.allowsResizing]
        return [features.width, features.height, features.x, features.y].contains { $0 != nil } || bars.contains { $0?.boolValue == false }
    }

    // WebKit hands its page menu here just before it pops it, so the gate trims it on the way to AppKit.
    @objc(_webView:contextMenu:forElement:)
    func contextMenu(_ webView: WKWebView, menu: NSMenu, element: NSObject?) -> NSMenu {
        dressLinkMenu(menu, element: element)
        dressInspectItem(menu)
        dressLinkSelection(menu)
        dressSelectionAndImage(menu, element: element)
        dressFieldMenu(menu)
        dressPageMenu(menu)
        dressWords(menu, element: element)
        PageMenuGate.arm(menu)
        return menu
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard !closing else { return }
        if closeAsk != nil { return settleClose(true) }
        Log.line("page closed itself at \(profile.logged(url?.host() ?? "a blank page"))")
        closed?(self)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor () -> Void) {
        run(PageDialog(kind: .alert, title: Self.dialogTitle(frame), message: message, defaultText: nil)) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor (Bool) -> Void) {
        run(PageDialog(kind: .confirm, title: Self.dialogTitle(frame), message: message, defaultText: nil)) {
            if case .accept = $0 { completionHandler(true) } else { completionHandler(false) }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        run(PageDialog(kind: .prompt, title: Self.dialogTitle(frame), message: prompt, defaultText: defaultText ?? "")) {
            if case .accept(let text) = $0 { completionHandler(text ?? "") } else { completionHandler(nil) }
        }
    }

    // WebKit asks before leaving a page with a beforeunload handler only through its private delegate, and leaves without one.
    @objc(_webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler:)
    func beforeUnload(_ webView: WKWebView, message: String, frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        if closeAsk != nil {
            closeShown = true
            return run(PageDialog(kind: .beforeUnload, title: Self.dialogTitle(frame), message: message, defaultText: "Leave")) { [weak self] in
                let leave = if case .accept = $0 { true } else { false }
                completionHandler(leave)
                self?.settleClose(leave)
            }
        }
        if leaveGranted {
            Log.line("beforeunload asked again for a load the user left for, answered Leave")
            return completionHandler(true)
        }
        leaveAsked = true
        onChange?(self)
        run(PageDialog(kind: .beforeUnload, title: Self.dialogTitle(frame), message: message, defaultText: "Leave")) { [weak self] in
            self?.leaveAsked = false
            if case .accept = $0 {
                completionHandler(true)
                if let self { self.onChange?(self) }
                return
            }
            completionHandler(false)
            guard let self, let web = self.web else { return }
            self.stayedFor = web.url
            self.commitSettled()
            self.onChange?(self)
            self.agentStayed()
        }
    }

    // A grant makes macOS ask for Hush itself the first time, so the user's answer comes first and WebKit's own prompt never shows.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        askSite(Self.kinds(type), top: origin, asking: frame.securityOrigin) { decisionHandler($0 ? .grant : .deny) }
    }

    // With no answer WebKit leaves the page's call waiting, so every way out of the ask answers it.
    func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        askSite([.location], top: origin, asking: frame.securityOrigin) { decisionHandler($0 ? .grant : .deny) }
    }

    // WebKit asks only while a click or key is being handled, and a page's ask at load resolves denied without reaching Hush, even for a granted site.
    @objc(_webView:requestNotificationPermissionForSecurityOrigin:decisionHandler:)
    func notificationAsk(_ webView: WKWebView, origin: WKSecurityOrigin, decisionHandler: @escaping (Bool) -> Void) {
        askSite([.notifications], top: origin, asking: origin, decide: decisionHandler)
    }

    // A service worker's client.focus() lands here, so the shell decides whether the tab shows.
    @objc(_focusWebViewFromServiceWorker:)
    func focusFromWorker(_ webView: WKWebView) { onWantsFront?(self) }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        if let files = takeArmedFiles() { return completionHandler(files) }
        // A task's page sits in a window the user never watches, so it opens no panel, and a lent tab's click can be Claude's, so only the user's own opens one there.
        guard onRefused == nil, !lent || ((web as? PageWebView)?.spendInput() ?? .infinity) < Self.activation else {
            Log.line("file chooser refused, since no press of the user's asked for it")
            onRefused?(.fileChooser)
            return completionHandler(nil)
        }
        chooseFiles(many: parameters.allowsMultipleSelection, folders: parameters.allowsDirectories, done: completionHandler)
    }
}
