import AppKit
import HushCore
import os
import WebKit

extension HushPage {
    func load(_ url: URL) { leaveFirst(for: url) { [weak self] in self?.start(url) } }

    // WebKit runs no beforeunload handler on a load that swaps processes, as one to another site does, so Hush runs the main frame's first.
    func leaveFirst(from here: URL? = nil, for target: URL?, unknown: Bool = false, then go: @escaping () -> Void) {
        if leaveShown {
            leaving = go
            return
        }
        leaveGranted = false
        guard let web, standsIn(from: here, for: target, unknown: unknown) else { return go() }
        leaveCheck += 1
        let check = leaveCheck
        leaving = go
        let settle = { [weak self] (answer: [Bool]?) in
            guard let self, check == leaveCheck, let go = leaving else { return }
            guard let answer, answer.count == 2 else {
                Log.line("page gave no answer to its beforeunload within 1 s, so it left unasked")
                leaving = nil
                // WebKit waits on a busy content process before it leaves its page, where Chromium leaves the renderer, so the page leaves the process first.
                if let web = self.web {
                    hangCheck?.cancel()
                    leaveProcess(web, for: target)
                }
                return go()
            }
            guard answer[0], answer[1] else {
                if answer[0] { Log.line("page asked to stay with no click in it, so it left unasked") }
                leaving = nil
                return go()
            }
            askLeave()
        }
        Race.first(within: 1, else: { nil as [Bool]? }, { done in
            web.callQuietly(Self.leaveScript, arguments: [:], in: nil, in: .defaultClient) { result in
                guard case .success(let value) = result else { return done([false, false]) }
                done(value as? [Bool] ?? [false, false])
            }
        }, then: settle)
    }

    private func standsIn(from page: URL? = nil, for target: URL?, unknown: Bool = false) -> Bool {
        guard let here = page ?? web?.url, target != nil || unknown, ["http", "https", "file"].contains(here.scheme?.lowercased() ?? "") else { return false }
        return crash == nil && !hung && openDialog == nil && (unknown || !(target.map { Self.keepsProcess(here, $0) } ?? false))
    }

    // A page's script can't reach Hush's world, so it can't swap out createEvent or dispatchEvent to skip the ask.
    private static let leaveScript = """
        const event = Document.prototype.createEvent.call(document, "BeforeUnloadEvent");
        event.initEvent("beforeunload", false, true);
        dispatchEvent(event);
        const asks = event.defaultPrevented || (typeof event.returnValue === "string" && event.returnValue !== "");
        return [asks, navigator.userActivation?.hasBeenActive === true];
        """

    private func askLeave() {
        leaveShown = true
        let title = web?.url?.site.map { "\($0) says" } ?? "This page says"
        run(PageDialog(kind: .beforeUnload, title: title, message: "", defaultText: "Leave")) { [weak self] answer in
            guard let self else { return }
            leaveShown = false
            let go = leaving
            leaving = nil
            guard case .accept = answer else {
                onChange?(self)
                agentStayed()
                return
            }
            leaveGranted = true
            go?()
        }
    }

    // WebKit moves a plain http page on a real host to a new process on every load, so only a same-site load between other pages keeps its own ask.
    private static func keepsProcess(_ a: URL, _ b: URL) -> Bool {
        sameSite(a, b) && !plainHTTP(a) && !plainHTTP(b)
    }

    private static func plainHTTP(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "http", let host = url.host(percentEncoded: false)?.lowercased() else { return false }
        return !(host == "localhost" || host.hasSuffix(".localhost") || host.hasPrefix("127.") || host == "::1" || host == "[::1]")
    }

    // WebKit swaps processes between registrable domains whatever the scheme, so the site rule leaves the scheme out.
    private static func sameSite(_ a: URL, _ b: URL) -> Bool {
        guard let x = a.host(percentEncoded: false)?.lowercased(), let y = b.host(percentEncoded: false)?.lowercased() else { return false }
        if x == y { return true }
        let list = PublicSuffixList.shared
        guard let domain = list.registrableDomain(x) else { return false }
        return domain == list.registrableDomain(y)
    }

    // WebKit closes a page that doesn't answer _tryClose within 50 ms, where Chromium waits 1 s, so the page first shows it can answer.
    func askToClose(_ answer: @escaping (_ leave: Bool) -> Void) {
        guard closeAsk == nil else { return }
        let tryClose = WebKitSPI.tryClose
        guard let web, crash == nil, !hung, openDialog == nil, tryClose.present else { return answer(true) }
        closeAsk = answer
        closeTried = false
        closeCheck += 1
        let check = closeCheck
        web.callQuietly("return true", in: nil, in: .defaultClient) { [weak self] _ in
            guard let self, check == closeCheck, closeAsk != nil, let web = self.web else { return }
            closeTried = true
            // A page with no process has nothing to ask, so WebKit answers at once.
            if tryClose.bool(web) == true { return settleClose(true) }
            // A page that turns the close down without asking never hears from WebKit again, so the tab stays.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, check == closeCheck, closeAsk != nil, !closeShown else { return }
                Log.line("page turned its close down without asking, so the tab stays")
                settleClose(false)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, check == closeCheck, closeAsk != nil, !closeTried else { return }
            Log.line("page gave no answer to its beforeunload within 1 s, so it closed unasked")
            settleClose(true)
        }
    }

    func settleClose(_ leave: Bool) {
        let ask = closeAsk
        closeAsk = nil
        closeShown = false
        ask?(leave)
    }
}
