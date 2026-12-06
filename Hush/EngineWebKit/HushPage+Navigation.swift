import AppKit
import HushCore
import os
import WebKit

extension HushPage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if action.request.url?.scheme == CertWarning.scheme {
            decisionHandler(.cancel)
            return answerWarning(action)
        }
        if action.request.url?.scheme == OwnPages.scheme, !opensOwnPage(action) {
            Log.line("a hush:// address Hush didn't open was refused")
            commitSettled()
            return decisionHandler(.cancel)
        }
        let main = action.targetFrame?.isMainFrame ?? true
        if let target = action.request.url, target.scheme == PageSource.scheme {
            // A site could send a tab to any page's source, fetched with the user's cookies, so only Hush's own load, a reload or history shows one.
            let ours = target == sourceLoad || action.navigationType == .reload || action.navigationType == .backForward
            let inside = PageSource.page(of: target).map { allows?($0) ?? true } ?? false
            guard main, ours, inside else {
                Log.line("a view-source address Hush didn't open was refused")
                commitSettled()
                return decisionHandler(.cancel)
            }
        }
        if takesAppLink(action) {
            commitSettled()
            return decisionHandler(.cancel)
        }
        // The scheme check comes first, since a refusal reports a block even for a page that loads anyway.
        if main, let target = action.request.url, !["about", "data"].contains(target.scheme ?? ""), let allows, !allows(target) {
            Log.line("navigation blocked by the allow list: \(profile.logged(target.host() ?? target.absoluteString))")
            commitSettled()
            return decisionHandler(.cancel)
        }
        // A link out of an extension's page or the extension list would load in that page's own view, so it goes the way a typed address does.
        if main, let target = action.request.url, profile.extensions.leaves(webView, for: target) {
            commitSettled()
            decisionHandler(.cancel)
            return DispatchQueue.main.async { [weak self] in self?.cross(to: target) }
        }
        if main { onNavigation?("policy", nil) }
        if action.shouldPerformDownload { return decisionHandler(.download) }
        guard main, action.navigationType == .linkActivated, let target = action.request.url else { return decisionHandler(.allow) }
        let flags = action.modifierFlags
        if flags.contains(.shift) || action.targetFrame != nil, peeksLink?(target, flags.contains(.shift)) == true {
            commitSettled()
            decisionHandler(.cancel)
            return openSeparately(target, foreground: true, opening: .peek)
        }
        if flags.contains(.command) {
            commitSettled()
            decisionHandler(.cancel)
            return openSeparately(target, foreground: flags.contains(.shift), opening: .tab)
        }
        decisionHandler(.allow)
    }

    // A modified click never reaches createWebView, so Hush opens its page itself with this page as the opener.
    func openSeparately(_ target: URL, foreground: Bool, opening: PageOpening) {
        guard let page = makeOpened?(nil) else { return }
        page.load(target)
        opened?(page, foreground, self, opening)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        stayedFor = nil
        pendingCommit = true
        let began = ProcessInfo.processInfo.systemUptime
        loadBegan = began
        loadCommitted = nil
        traceStart(webView, navigation, at: began)
        onLoadStart?()
        onNavigation?("start", nil)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        commits += 1
        network.committed()
        let committed = ProcessInfo.processInfo.systemUptime
        loadCommitted = committed
        traceCommit(webView, navigation, at: committed)
        shownNavigation = navigation
        documentURL = webView.url
        settleBackdrop(webView, committed: webView.url)
        forgetPiPFrames()
        commitSettled()
        dropSignIns()
        sourceLoad = nil
        dropAsks()
        appLinkAsked = false
        // A commit means a content process that answers, which is how a cross-site address leaves a hung one.
        hung = false
        hangCheck?.cancel()
        leavingHung = false
        held = nil
        unreached = nil
        leaveGranted = false
        crash = nil
        refused = [:]
        if let warning, Self.unreachable(webView) != warning.url { self.warning = nil }
        if let failure, Self.unreachable(webView) != failure { self.failure = nil }
        if originAfterCommit {
            originAfterCommit = false
            webView.reloadFromOrigin()
        }
        siteSheet = false
        // A new document starts out of full screen, so the shell gives the card back.
        if pageFullScreen { fullScreenAsked(false) }
        if let url, warning == nil, failure == nil {
            profile.visited(self, url: url, typed: typedLoad == url)
            typedLoad = nil
        }
        if url?.host() != nil { zoomFactor = CGFloat(profile.zoom(for: url)); web?.pageZoom = zoomFactor }
        iconsCommitted()
        applySiteCSS()
        securityChanged()
        profile.extensions.committed(self)
        onNavigation?("commit", nil)
        onChange?(self)
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        traceCrossing(webView, navigation)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        traceFinish(webView, navigation)
        applySiteCSS()
        runSiteScript()
        readIcons()
        logLoad()
        onNavigation?("finish", nil)
        onChange?(self)
    }

    private func traceStart(_ webView: WKWebView, _ navigation: WKNavigation?, at began: TimeInterval) {
        Self.tracedLoads += 1
        let place = tracePlace
        let host = traceHost(webView, place)
        traced = TracedLoad(id: Self.tracedLoads, began: began, host: host, origin: webView.url.flatMap(SiteAnswers.origin), navigation: navigation)
        Tracer.note(.load(id: Self.tracedLoads, step: .start(place: place, host: host)), at: began)
    }

    private func traceHost(_ webView: WKWebView, _ place: TraceEntry.Place) -> String? {
        let url = webView.url
        let named = place == .tab && ["http", "https"].contains(url?.scheme ?? "")
        return named ? url?.host() : nil
    }

    // A lent tab sits in a Space's tabs too, so the lend and the task are told apart before the tab.
    private var tracePlace: TraceEntry.Place {
        if lent { return .lent }
        if keepsPopupsInside { return .task }
        if profile.dir == nil { return .private }
        if inTabs?() == true { return .tab }
        if let browser, !browser.isPopup { return .little }
        return .other
    }

    // A load that leaves its origin and comes back commits where it started, so each redirect is checked and the commit too.
    private func traceCrossing(_ webView: WKWebView, _ navigation: WKNavigation?) {
        guard let load = tracing(navigation), webView.url.flatMap(SiteAnswers.origin) != load.origin else { return }
        traced?.crossed = true
    }

    private func tracing(_ navigation: WKNavigation?) -> TracedLoad? {
        guard let traced, traced.navigation === navigation else { return nil }
        return traced
    }

    private func traceCommit(_ webView: WKWebView, _ navigation: WKNavigation?, at now: TimeInterval) {
        let pid = contentProcess
        if pid > 0 {
            tracedProcess = pid
            if Self.tracedProcesses.insert(pid).inserted { Tracer.note(.process(pid: pid, change: .started), at: now) }
        }
        guard let load = tracing(navigation) else { return }
        traced?.committed = now
        traceCrossing(webView, navigation)
        let host = traceHost(webView, tracePlace)
        Tracer.note(.load(id: load.id, step: .commit(ms: (now - load.began) * 1000, pid: pid > 0 ? pid : nil, host: host == load.host ? nil : host)), at: now)
    }

    private static let readScript = """
        const n = performance.getEntriesByType("navigation")[0], p = performance.getEntriesByType("paint")[0]
        return { now: performance.now(), paint: p?.startTime, requestStart: n?.requestStart, responseStart: n?.responseStart,
                 responseEnd: n?.responseEnd, redirectStart: n?.redirectStart, redirectEnd: n?.redirectEnd,
                 dom: n?.domContentLoadedEventEnd, loaded: n?.loadEventEnd, type: n?.type }
        """

    // WebKit's first paint progress event never fires in a window on no screen, so the paint comes from the page's own entry in the same read.
    private func traceFinish(_ webView: WKWebView, _ navigation: WKNavigation?) {
        guard let load = tracing(navigation) else { return }
        traced = nil
        let finished = Tracer.now
        // A page's own script can replace performance's methods, so the read runs in Hush's world.
        webView.callQuietly(Self.readScript, in: nil, in: .defaultClient) { result in
            let answered = Tracer.now
            let committed = load.committed ?? load.began
            let reading = PageReading(try? result.get(), age: (answered - load.began) * 1000, waited: (answered - finished) * 1000,
                                      committed: (committed - load.began) * 1000, crossed: load.crossed)
            if let paint = reading.paint { Tracer.note(.load(id: load.id, step: .paint(ms: paint)), at: max(load.began + paint / 1000, committed)) }
            Tracer.note(.load(id: load.id, step: .finish(ms: (finished - load.began) * 1000, timing: reading.timing)), at: finished)
        }
    }

    private func traceFail(_ navigation: WKNavigation?, _ error: Error) {
        guard let load = tracing(navigation) else { return }
        traced = nil
        let error = error as NSError
        guard error.code != NSURLErrorCancelled, !Self.becameDownload(error) else { return }
        let now = Tracer.now
        Tracer.note(.load(id: load.id, step: .fail(ms: (now - load.began) * 1000, code: "\(error.domain) \(error.code)")), at: now)
    }

    private func traceProcessEnd(_ reason: String) {
        let pid = tracedProcess
        tracedProcess = 0
        guard pid > 0, Self.tracedProcesses.remove(pid) != nil else { return }
        Tracer.note(.process(pid: pid, change: .ended(reason: reason)))
    }

    // Only tabs are timed, so a private window and a task's page leave no host in the log.
    private func logLoad() {
        guard inTabs?() == true, url?.scheme?.hasPrefix("http") == true, let began = loadBegan, let committed = loadCommitted, committed >= began, let host = url?.host() else { return }
        loadBegan = nil
        let seconds = { (at: TimeInterval) in String(format: "%.2f s", at - began) }
        Log.line("page loaded \(profile.logged(host)): shown after \(seconds(committed)), done after \(seconds(ProcessInfo.processInfo.systemUptime))")
    }

    // WebKit shows what it can and asks before anything else, so an attachment or a type it can't show becomes a download.
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        let attachment = disposition.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment")
        let shows = !attachment && response.canShowMIMEType
        if shows, response.isForMainFrame { mainFile = response.response.mimeType.map { ($0, response.response.suggestedFilename ?? "", response.response.url) } }
        decisionHandler(shows ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        profile.track(download, from: self)
        closeIfOnlyDownload(webView)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        commitSettled()
        profile.track(download, from: self)
        closeIfOnlyDownload(webView)
    }

    // Chromium closes a tab whose first load only downloads a file, where a Little window keeps its page, so the tab the user used before shows again.
    private func closeIfOnlyDownload(_ webView: WKWebView) {
        guard webView.backForwardList.currentItem == nil, held == nil, inTabs?() == true else { return }
        Log.line("a tab's first load only downloaded a file, so the tab closed")
        // The download's own callback is still on the stack, so the page closes a turn later.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            closed?(self)
        }
    }

    static func becameDownload(_ error: Error) -> Bool {
        (error as NSError).domain == "WebKitErrorDomain" && (error as NSError).code == 102
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        traceFail(navigation, error)
        leaveGranted = false
        commitSettled()
        let code = (error as NSError).code
        onNavigation?("fail", error)
        // A load that turned into a download ends with WebKit's frame load interrupted error, which is no failure.
        guard code != NSURLErrorCancelled, !Self.becameDownload(error) else { return }
        let domain = (error as NSError).domain
        Log.line("navigation failed: \(code == NSURLErrorCannotFindHost ? "name not resolved" : code == NSURLErrorNotConnectedToInternet ? "offline" : "other error, \(domain) \(code)")")
        if showWarning(for: error as NSError) || showFailure(for: error as NSError) { return }
        // An extension's scheme fails with no failing address, so a restored page names the address it was saved on.
        if webView.url == nil {
            unreached = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? held?.url ?? requested
        }
        onChange?(self)
    }

    // WebKit fails a load whose certificate the Mac doesn't trust and shows nothing, so Hush shows its own warning at that address.
    private func showWarning(for error: NSError) -> Bool {
        guard CertWarning.isCertificate(error), let web, let failed = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL,
              let host = failed.host() else { return false }
        guard WebKitSPI.loadAlternateHTML.present else { return false }
        var print = CertTrust.site(of: failed).flatMap { refused[$0] }
        if let peer = error.userInfo[NSURLErrorFailingURLPeerTrustErrorKey], CFGetTypeID(peer as CFTypeRef) == SecTrustGetTypeID(),
           let leaf = CertTrust.leaf(of: peer as! SecTrust) {
            print = CertTrust.print(of: leaf)
        }
        let showing = warning?.url == failed && Self.unreachable(web) == failed
        warning = (failed, print)
        failure = nil
        // A reload that fails again leaves the warning where it is, and a second one would add a history entry.
        if showing { return false }
        Log.line("certificate warning shown, error \(error.code), \(print == nil ? "with no certificate to proceed on" : "can proceed")")
        Self.show(CertWarning.html(host: host, code: error.code, proceeds: print != nil), at: failed, in: web)
        return true
    }

    // WebKit fails a load and leaves the page before it in place, so Hush shows its own page at the address that failed.
    private func showFailure(for error: NSError) -> Bool {
        guard !CertWarning.isCertificate(error), let cause = LoadFailure.cause(domain: error.domain, code: error.code), let web,
              let failed = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL, WebKitSPI.loadAlternateHTML.present else { return false }
        let page: (html: String, sentence: String, kind: String)
        if ["http", "https"].contains(failed.scheme ?? ""), let host = failed.host() {
            page = (LoadError.html(host: host, cause: cause), cause.sentence, cause.rawValue)
        } else if [OwnPages.scheme, "chrome"].contains(failed.scheme ?? "") {
            page = (LoadError.html(missing: failed), LoadError.noPage, "noPage")
        } else if failed.isFileURL {
            // Chromium titles its page for a missing file with the whole address, so the row reads the same.
            page = (LoadError.html(host: failed.absoluteString, cause: cause), cause.sentence, cause.rawValue)
        } else {
            return false
        }
        // Another try that fails leaves the page where it is, and a second one would add a history entry.
        if failure == failed, Self.unreachable(web) == failed {
            web.callAsyncJavaScript("document.getElementById('cause').textContent = sentence", arguments: ["sentence": page.sentence], in: nil, in: .page) { _ in }
            return false
        }
        failure = failed
        warning = nil
        Log.line("load error page shown, \(page.kind)")
        Self.show(page.html, at: failed, in: web)
        return true
    }


    private static func show(_ html: String, at url: URL, in web: WKWebView) {
        typealias Call = @convention(c) (NSObject, Selector, NSString, NSURL?, NSURL) -> Unmanaged<AnyObject>?
        let alternate = WebKitSPI.loadAlternateHTML
        _ = alternate.imp(web, as: Call.self)?(web, alternate.selector, html as NSString, nil, url as NSURL)
    }

    static func unreachable(_ web: WKWebView) -> URL? {
        WebKitSPI.unreachableURL.object(web) as? URL
    }

    // Another page can point this one at the warning's own links, so only a click in the warning itself answers it.
    private func answerWarning(_ action: WKNavigationAction) {
        let clicked = action.userInitiated != false
        guard let own = warning?.url ?? failure, let web, clicked, action.sourceFrame.webView === web, action.sourceFrame.isMainFrame,
              Self.unreachable(web) == own else { return Log.line("certificate warning: an answer from outside the warning dropped") }
        guard let warning else {
            Log.line("load error page: tried again")
            return reload()
        }
        if action.request.url?.absoluteString == "\(CertWarning.scheme):proceed" {
            guard let print = warning.print, let site = CertTrust.site(of: warning.url) else { return }
            profile.certs.proceed(at: site, with: print)
            Log.line("certificate warning: proceeded")
            // A reload adds an entry after the warning's, so the page takes the warning's own entry.
            web.callAsyncJavaScript("location.replace(address)", arguments: ["address": warning.url.absoluteString], in: nil, in: .page) { _ in }
        } else if web.canGoBack {
            Log.line("certificate warning: went back")
            web.goBack()
        } else {
            Log.line("certificate warning: backed out with no history")
            onBackedOut?(self, warning.url.absoluteString)
        }
    }

    // A stopped load never reaches its end, so its pick ends with no icon, unless a newer load already has the page.
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        traceFail(navigation, error)
        onNavigation?("fail", error)
        if navigation === shownNavigation, !pendingCommit, !iconPicked { return iconsNamedNone() }
        onChange?(self)
    }

    // Never log the username or password.
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust {
            let site = CertTrust.site(space.host, space.port)
            if profile.certs.accepts(trust, at: site) { return completionHandler(.useCredential, URLCredential(trust: trust)) }
            // The Mac's own check decides, and a load it fails names its certificate here for the warning's Proceed.
            refused[site] = CertTrust.leaf(of: trust).map(CertTrust.print)
            return completionHandler(.performDefaultHandling, nil)
        }
        let asks = [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM]
        guard asks.contains(space.authenticationMethod) else { return completionHandler(.performDefaultHandling, nil) }
        let scheme = space.protocol ?? "http"
        let site = space.port == 0 || space.port == (scheme == "https" ? 443 : 80) ? space.host : "\(space.host):\(space.port)"
        if let onRefused {
            Log.line("sign-in prompt for \(profile.logged(site)) cancelled")
            completionHandler(.rejectProtectionSpace, nil)
            return onRefused(.signIn(authority: "\(scheme)://\(site)"))
        }
        // Chromium calls a page on its own machine trustworthy over plain http too.
        let local = ["localhost", "127.0.0.1", "::1"].contains(space.host) || space.host.hasSuffix(".localhost")
        signIns.append(SignIn(site: site, secure: scheme == "https" || local, proxy: space.isProxy(), answer: completionHandler))
        if dialogs == nil { Log.line("sign-in on \(profile.logged(site)) waits for its tab to show") }
        nextSignIn()
    }

    // WebKit reports a hang 3 s after the unanswered input and the ping takes 1 s, so 12 s more puts the prompt at Chromium's 16 s.
    @objc(_webViewWebProcessDidBecomeUnresponsive:)
    func becameUnresponsive(_ webView: WKWebView) {
        guard webView === web, !hung, crash == nil else { return }
        Log.line("WebKit reported the page unresponsive at \(profile.logged(url?.absoluteString ?? "a blank page"))")
        checkHang(after: 12)
    }

    // WebKit also calls a page responsive when its view leaves the window, so the report counts only once a ping answers.
    @objc(_webViewWebProcessDidBecomeResponsive:)
    func becameResponsive(_ webView: WKWebView) {
        guard webView === web, hung else { return }
        ping { [weak self] answered in if answered { self?.respondingAgain() } }
    }

    // WebKit calls this private report in place of the public one when the delegate answers it, and only this one names the cause.
    @objc(_webView:webContentProcessDidTerminateWithReason:)
    func processTerminated(_ webView: WKWebView, reason: Int) {
        let names = ["it went over its memory limit", "it went over its CPU limit", "the client asked", "it crashed"]
        let words = names.indices.contains(reason) ? names[reason] : "unknown"
        // Reason 0 is WebKit's memory limit kill, which Chromium reports as out of memory, so the cover and the task say so too.
        processGone("WebKit's content process ended, reason \(reason): \(words)", reason == 0 ? .outOfMemory : .crashed, reason: words)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        processGone("WebKit's content process ended")
    }

    private func processGone(_ why: String, _ gone: PageCrash = .crashed, reason: String = "unknown") {
        traceProcessEnd(reason)
        hung = false
        // A page with no process has no handler left to run, so a close that waited on it goes ahead.
        if closeAsk != nil { settleClose(true) }
        if leavingHung {
            leavingHung = false
            return
        }
        if reloadWhenGone != nil { return reloadAfterKill() }
        processEnded(why, gone)
    }

    // WebKit may or may not report the end of a content process its client killed, so whichever comes first reloads.
    // WebKit's reload of an ended process takes the cached page whatever its options, so a forced one reloads again once it commits.
    func reloadAfterKill() {
        guard let bypassingCache = reloadWhenGone, let web else { return }
        reloadWhenGone = nil
        Log.line("page reloaded after it stopped responding at \(profile.logged(url?.absoluteString ?? "a blank page"))")
        originAfterCommit = bypassingCache
        web.reload()
        onChange?(self)
    }
}
