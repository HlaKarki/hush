import AppKit
import HushCore
import os
import WebKit

extension HushPage {
    // The shared session caches under ~/Library/Caches/<bundle id> and keeps cookies outside any Space, so icons come through an ephemeral one.
    // A connection kept from one visit to the next tells an icon's server both are one person's, so each profile, a private one too, has its own.
    private static let iconSessions = NSMapTable<HushProfile, URLSession>.weakToStrongObjects()
    private static func iconSession(of profile: HushProfile) -> URLSession {
        if let made = iconSessions.object(forKey: profile) { return made }
        let made = HostMap.iconSession()
        iconSessions.setObject(made, forKey: profile)
        return made
    }
    // An icon is a few KB and a site picks its size, so a body past 1 MB is never decoded.
    nonisolated static let iconLimit = 1 << 20
    // The icon session would send CFNetwork's user agent, so an icon sends the page's, which WebKit builds with no view since a worker's banner can come before any page.
    static let pageAgent: String? = {
        let me = UnsafeMutableRawPointer(bitPattern: -2)
        func call<T>(_ name: String, _ type: T.Type) -> T? { dlsym(me, name).map { unsafeBitCast($0, to: type) } }
        guard let make = call("WKStringCreateWithUTF8CString", (@convention(c) (UnsafePointer<CChar>) -> OpaquePointer?).self),
              let build = call("WKPageCopyStandardUserAgentWithApplicationName", (@convention(c) (OpaquePointer) -> OpaquePointer?).self),
              let read = call("WKStringCopyCFString", (@convention(c) (CFAllocator?, OpaquePointer) -> Unmanaged<CFString>?).self),
              let release = call("WKRelease", (@convention(c) (OpaquePointer) -> Void).self) else {
            _ = WebKitSPI.check(false, "WKPageCopyStandardUserAgentWithApplicationName", "an icon fetch names Hush in its user agent")
            return nil
        }
        guard let name = make(HushProfile.agentName) else { return nil }
        defer { release(name) }
        guard let agent = build(name) else { return nil }
        defer { release(agent) }
        return (read(nil, agent)?.takeRetainedValue() as String?).flatMap { $0.isEmpty ? nil : $0 }
    }()

    // A banner's icon names no profile, so its session serves that one fetch.
    static func iconData(at address: URL, timeout: TimeInterval) async -> Data? {
        let session = HostMap.iconSession()
        defer { session.finishTasksAndInvalidate() }
        return await iconAnswer(at: address, timeout: timeout, agent: pageAgent, session: session).data
    }

    // A nonisolated async call runs off the main actor, so reading up to 1 MB byte by byte never holds the main thread.
    nonisolated private static func iconAnswer(at address: URL, timeout: TimeInterval, agent: String?, session: URLSession) async -> (data: Data?, status: Int?) {
        guard ["http", "https"].contains(address.scheme?.lowercased() ?? "") else { return (nil, nil) }
        var request = URLRequest(url: address)
        request.timeoutInterval = timeout
        if let agent { request.setValue(agent, forHTTPHeaderField: "User-Agent") }
        guard let (bytes, response) = try? await session.bytes(for: request) else { return (nil, nil) }
        let status = (response as? HTTPURLResponse)?.statusCode
        guard status == 200 else {
            bytes.task.cancel()
            return (nil, status)
        }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > iconLimit {
                    bytes.task.cancel()
                    return (nil, status)
                }
            }
        } catch {
            return (nil, status)
        }
        return (data, status)
    }

    static func icon(from data: Data?) -> NSImage? {
        guard let data, data.count <= iconLimit else { return nil }
        return NSImage(data: data)
    }

    struct IconState {
        var page: URL?
        var plan: [TabIcon.Candidate]?
        var run = 0
        var ready = false
        var fetching = false
    }

    static let iconWorld = WKContentWorld.world(name: "hush-icons")
    static let iconMessage = "hushIcons"

    // Chromium reads the icon links at the load's end and again on each change a script makes, so the head is watched after the load.
    static func addIcons(to configuration: WKWebViewConfiguration) {
        let content = configuration.userContentController
        content.addUserScript(iconUserScript)
        content.add(IconMessages.shared, contentWorld: iconWorld, name: iconMessage)
    }

    private static let iconUserScript = WKUserScript(source: iconScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: iconWorld)

    private static let iconScript = """
        (() => {
          const read = () => {
            const links = [];
            for (const l of document.head?.children ?? []) {
              if (!(l instanceof HTMLLinkElement) || !/icon/i.test(l.rel)) continue;
              links.push({ rel: l.rel, href: l.getAttribute("href") ? l.href : "", sizes: l.getAttribute("sizes") ?? "", media: !l.media || matchMedia(l.media).matches });
            }
            return JSON.stringify(links);
          };
          let last = null;
          globalThis.hushIcons = () => (last = read());
          const isLink = node => node instanceof HTMLLinkElement;
          const head = document.head;
          if (!head) return;
          new MutationObserver(records => {
            if (last === null || !records.some(r => isLink(r.target) || [...r.addedNodes, ...r.removedNodes].some(isLink))) return;
            const now = read();
            if (now === last) return;
            last = now;
            window.webkit.messageHandlers.\(iconMessage).postMessage(now);
          }).observe(head, { childList: true, subtree: true, attributes: true, attributeFilter: ["href", "rel", "sizes", "media"] });
        })();
        """

    // A commit to another site drops the icon at once, and one on the same site keeps it until the new page's pick ends.
    func iconsCommitted() {
        let kept = Site.same(icons.page, url)
        if !kept { favicon = nil }
        // A pick the commit cut short never finished, so the new page's links fetch again even when they match.
        if !kept || favicon == nil || icons.fetching { icons.plan = nil }
        icons.ready = false
        icons.fetching = false
        icons.run += 1
        iconPicked = false
        icons.page = url
    }

    func readIcons() {
        guard let web, let url else { return }
        // Hush's warning and failure pages stand for Chromium's error pages, which fetch no icon (content_favicon_driver.cc 247-252).
        if warning != nil || failure != nil { return iconsNamedNone() }
        // Hush reads icons only on http pages, so any other page ends its pick with none and a late saved lookup can't land there.
        guard url.scheme == "http" || url.scheme == "https" else { return iconsNamedNone() }
        icons.ready = true
        let commit = commits
        web.runQuietly("globalThis.hushIcons?.() ?? \"[]\"", in: nil, in: Self.iconWorld) { [weak self, weak web] result in
            // A read fails when its view is torn down, so only the page's own view may end the pick with none.
            guard let self, let web, web === self.web, commit == commits else { return }
            guard case .success(let value) = result, let text = value as? String else { return iconsNamedNone() }
            iconsListed(text)
        }
    }

    func iconsNamedNone() {
        icons.plan = nil
        icons.fetching = false
        icons.run += 1
        iconPicked = true
        favicon = nil
        onChange?(self)
    }

    func iconsChanged(_ text: String) {
        guard icons.ready else { return }
        iconsListed(text)
    }

    // Links that pick the icons the shown one came from fetch nothing, so a page that only moves its address keeps its icon.
    private func iconsListed(_ text: String) {
        guard let url else { return }
        let links = (try? JSONDecoder().decode([TabIcon.Link].self, from: Data(text.utf8))) ?? []
        let plan = TabIcon.candidates(links, page: url)
        guard plan != icons.plan else {
            if !icons.fetching, !iconPicked { iconPicked = true; onChange?(self) }
            return
        }
        icons.plan = plan
        icons.run += 1
        icons.fetching = true
        let run = icons.run
        Task { [weak self] in await self?.fetchIcons(plan, run: run) }
    }

    // Chromium skips an icon that answered 404 in this profile before, so the pick does too.
    private func fetchIcons(_ plan: [TabIcon.Candidate], run: Int) async {
        var best: (image: NSImage, data: Data, score: Float)?
        for candidate in plan {
            guard TabIcon.keepsFetching(best: best?.score, next: candidate) else { break }
            if profile.iconMissing(candidate.url) { continue }
            let (data, missing) = await Self.fetchedIcon(candidate.url, session: Self.iconSession(of: profile))
            guard icons.run == run else { return }
            if missing { profile.iconMissed(candidate.url) }
            guard let data, let image = Self.icon(from: data) else { continue }
            let score = TabIcon.score(Self.frames(of: image))
            if score > best?.score ?? 0 { best = (image, data, score) }
        }
        icons.fetching = false
        iconPicked = true
        favicon = best?.image
        if let best, let url { profile.keepIcon(best.image, from: best.data, for: url) }
        onChange?(self)
    }

    private static func fetchedIcon(_ address: URL, session: URLSession) async -> (data: Data?, missing: Bool) {
        if address.scheme == "data" { return (inline(address.absoluteString), false) }
        let answer = await iconAnswer(at: address, timeout: 5, agent: pageAgent, session: session)
        return (answer.data, answer.status == 404)
    }

    // Chromium scores a download by its frames' pixel sizes, and draws an SVG at 32 px, so a rep with no pixels of its own counts as that.
    private static func frames(of image: NSImage) -> [TabIcon.Size] {
        image.representations.map { rep in (rep as? NSBitmapImageRep).map { TabIcon.Size($0.pixelsWide, $0.pixelsHigh) } ?? TabIcon.drawn }
    }

    // A data: icon holds its bytes, and its raw text often isn't a URL Foundation will parse.
    private static func inline(_ text: String) -> Data? {
        guard text.hasPrefix("data:"), let comma = text.firstIndex(of: ",") else { return nil }
        let meta = text[text.index(text.startIndex, offsetBy: 5)..<comma]
        let body = String(text[text.index(after: comma)...])
        let plain = body.removingPercentEncoding ?? body
        return meta.hasSuffix(";base64") ? Data(base64Encoded: plain) : Data(plain.utf8)
    }
}

@MainActor
final class IconMessages: NSObject, WKScriptMessageHandler {
    static let shared = IconMessages()

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let text = message.body as? String, let page = (message.webView as? PageWebView)?.owner else { return }
        page.iconsChanged(text)
    }
}
