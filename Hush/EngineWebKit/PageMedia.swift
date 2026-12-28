import Foundation
import WebKit

// WebKit tells an app nothing about a page's audio and video elements, so a script in the page reports them and takes the media bar's presses.
struct PageMedia {
    var playing: Bool?
    var started = Date.distantPast
    var previous = false
    var next = false
    // The uptime the page last made sound, which keeps a tab the user just paused awake.
    var heard: TimeInterval?

    static let handler = "hushMedia"
    // Chromium keeps a tab that played sound awake for a minute, so a paused song can play on from the media bar.
    static let awake: TimeInterval = 60

    var keepsAwake: Bool {
        if playing == true { return true }
        guard let heard else { return false }
        return ProcessInfo.processInfo.systemUptime - heard < Self.awake
    }

    // A muted element and a video with no audio track take no part, so a silent clip WebKit pauses out of sight shows no media bar.
    static let script = """
        (() => {
          if (\(PageDOM.own("__hushMedia"))) return;
          const post = body => { try { window.webkit.messageHandlers.\(handler).postMessage(body); } catch {} };
          const none = { playing: null, previous: false, next: false };
          const handlers = {};
          const live = new Set();
          const wired = new WeakSet();
          let current = null;
          let last = "";
          const sounds = el => !el.paused && !el.ended && !el.muted;
          const tracked = "audioTracks" in HTMLMediaElement.prototype;
          const voiced = el => !(el instanceof HTMLVideoElement) || (tracked ? el.audioTracks.length > 0 : el.webkitAudioDecodedByteCount > 0);
          const listened = new WeakSet();
          // An element the page never played is only loaded ahead, so it counts once it plays.
          const played = new WeakSet();
          const report = () => {
            let playing = current ? false : null;
            for (const el of live) if (sounds(el)) playing = true;
            const body = { playing, previous: !!handlers.previoustrack, next: !!handlers.nexttrack };
            const key = JSON.stringify(body);
            if (key === last) return;
            last = key;
            post(body);
          };
          const seen = event => {
            const el = event.target;
            if (!(el instanceof HTMLMediaElement)) return;
            if (tracked && el instanceof HTMLVideoElement && !listened.has(el)) {
              listened.add(el);
              el.audioTracks.addEventListener("addtrack", () => seen({ type: "addtrack", target: el }));
            }
            if (event.type === "play" || event.type === "playing" || !el.paused) played.add(el);
            if (event.type === "ended" || event.type === "emptied" || el.muted || !voiced(el)) {
              live.delete(el);
              if (current === el) current = [...live].pop() ?? null;
            } else if (played.has(el)) {
              live.add(el);
              if (["play", "playing", "volumechange"].includes(event.type) || !current) current = el;
            }
            report();
          };
          const kinds = ["play", "playing", "pause", "ended", "emptied", "volumechange", "loadedmetadata", ...(tracked ? [] : ["timeupdate"])];
          for (const kind of kinds) EventTarget.prototype.addEventListener.call(document, kind, seen, true);
          const play = HTMLMediaElement.prototype.play;
          HTMLMediaElement.prototype.play = function () {
            // An element outside the document sends its events to nobody else, so it gets its own listeners.
            if (!wired.has(this)) {
              wired.add(this);
              for (const kind of kinds) this.addEventListener(kind, seen);
            }
            return play.apply(this, arguments);
          };
          const session = window.MediaSession && MediaSession.prototype;
          if (session) {
            const set = session.setActionHandler;
            session.setActionHandler = function (action, handler) {
              const out = set.call(this, action, handler);
              if (handler) handlers[action] = handler; else delete handlers[action];
              report();
              return out;
            };
          }
          const control = what => {
            const action = { next: "nexttrack", previous: "previoustrack" }[what] ?? what;
            const handler = handlers[action];
            if (handler) return void handler({ action });
            if (what === "play") current?.play()?.catch(() => {});
            if (what === "pause") for (const el of live) el.pause();
          };
          Object.defineProperty(window, "__hushMedia", { value: Object.freeze({ control }) });
          addEventListener("pagehide", () => { last = ""; post(none); });
          addEventListener("pageshow", event => { if (event.persisted) { last = ""; report(); } });
          post(none);
        })();
        """
}

private final class MediaMessages: NSObject, WKScriptMessageHandler {
    static let shared = MediaMessages()

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any],
              let page = (message.webView as? PageWebView)?.owner else { return }
        page.mediaReported(playing: body["playing"] as? Bool, previous: body["previous"] as? Bool == true, next: body["next"] as? Bool == true)
    }
}

extension HushPage {
    private static let mediaUserScript = WKUserScript(source: PageMedia.script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)

    static func addMedia(to configuration: WKWebViewConfiguration) {
        let content = configuration.userContentController
        content.addUserScript(mediaUserScript)
        content.add(MediaMessages.shared, contentWorld: .page, name: PageMedia.handler)
        addPiP(to: configuration)
    }

    var mediaPlaying: Bool? { media.playing }
    var mediaStarted: Date { media.started }
    var hasMediaPlayer: Bool { media.playing != nil }
    var mediaSkips: (previous: Bool, next: Bool) { (media.previous, media.next) }

    // WebKit publishes Now Playing from its GPU process through MediaRemote, which this process can't read, so only WebKit's own answer says.
    func nowPlayingSession() async -> NowPlayingSession? {
        typealias Answer = @convention(block) (Bool, Bool, NSString?, Double, Double, Int) -> Void
        typealias Call = @convention(c) (NSObject, Selector, Answer) -> Void
        let spi = WebKitSPI.nowPlayingInfo
        guard let web, let ask = spi.imp(web, as: Call.self) else { return nil }
        // The web content process answers, and a hung one never does, so the read gives up after 2 s.
        return await Race.first(within: 2, else: { .timedOut }, { done in
            // WebKit names no queue for its answer, so the answer hops to the main queue, where the 2 s timer runs too.
            let answer: Answer = { active, registered, title, _, _, _ in
                let session = NowPlayingSession.answered(active: active, registered: registered, title: title as String? ?? "")
                DispatchQueue.main.async { done(session) }
            }
            ask(web, spi.selector, answer)
        })
    }

    func controlMedia(_ control: MediaControl) {
        Log.line("media \(control.rawValue)")
        web?.evaluateJavaScript("\(PageDOM.own("__hushMedia"))?.control(\"\(control.rawValue)\"); true", in: nil, in: .page) { _ in }
    }

    fileprivate func mediaReported(playing: Bool?, previous: Bool, next: Bool) {
        guard playing != media.playing || previous != media.previous || next != media.next else { return }
        if playing == true, media.playing != true { media.started = Date() }
        if playing != true, media.playing == true { media.heard = ProcessInfo.processInfo.systemUptime }
        media.playing = playing
        media.previous = previous
        media.next = next
        onChange?(self)
    }
}

extension PageWebView {
    // A test's click could start a page's media, so each page of a test instance is muted before it loads anything and the user's own mute only changes the row.
    func keepSilent() {
        guard WebKitSPI.setPageMuted.present else { return failSilence() }
        WebKitSPI.setPageMuted.set(self, 1 as UInt)
        guard (WebKitSPI.mediaMutedState.uint(self) ?? 0) & 1 == 1 else { return failSilence() }
    }

    private func failSilence() {
        Log.line("FAIL a test page could not be muted, so its media stays suspended")
        setAllMediaPlaybackSuspended(true)
    }
}
