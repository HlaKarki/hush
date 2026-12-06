import AppKit
import HushCore
import os
import WebKit

extension HushPage {
    // The page's full screen is Hush's script filling the view, so the shell's card fills the window.
    func fullScreenAsked(_ on: Bool) {
        guard on != pageFullScreen else { return }
        pageFullScreen = on
        let site = profile.logged(url?.host() ?? "a page")
        if on {
            guard let fullScreen else { return Log.line("full screen from \(site) stays in its window") }
            Log.line("full screen from \(site)")
            fullScreen.enterFullScreen(self)
        } else {
            Log.line("full screen over")
            fullScreen?.exitFullScreen(self)
        }
    }

    func leaveFullScreen() {
        guard pageFullScreen, let web else { return }
        pageFullScreen = false
        Log.line("full screen ended by Hush")
        // The shell gives the card back right after this, and a page reads its size as it leaves full screen, so the leave waits for that layout.
        // Chromium's own leave gives the page no activation, so the call runs quietly.
        DispatchQueue.main.async { [weak web] in
            web?.callQuietly("window.__hushFullScreen?.leave()", in: nil, in: .page)
        }
    }

    // Element full screen in WebKit moves the view into a window of its own on a screen, so Hush's script takes the page's
    // full screen calls in every frame, fills the view with the element and tells the top frame, which tells Hush.
    static func addFullScreen(to configuration: WKWebViewConfiguration) {
        let content = configuration.userContentController
        content.addUserScript(fullScreenUserScript)
        content.add(PageMessages.shared, contentWorld: .page, name: PageMessages.fullScreen)
    }

    private static let fullScreenUserScript = WKUserScript(source: fullScreenScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)

    private static let fullScreenScript = """
        (() => {
          const key = "__hushFullScreen";
          if (Object.prototype.hasOwnProperty.call(window, key)) return;
          const isTop = window.top === window;
          let current = null, dressed = null;
          const dressing = [["position", "fixed"], ["inset", "0"], ["width", "100%"], ["height", "100%"], ["max-width", "none"],
            ["max-height", "none"], ["min-width", "0"], ["min-height", "0"], ["margin", "0"], ["transform", "none"],
            ["z-index", "2147483647"], ["box-sizing", "border-box"]];
          const isFrame = el => el.localName === "iframe" || el.localName === "frame";
          const kept = ["color", "background-color", "overflow-x", "overflow-y", "padding-top", "padding-right", "padding-bottom", "padding-left",
            ...["top", "right", "bottom", "left"].flatMap(side => ["width", "style", "color"].map(part => "border-" + side + "-" + part))];
          const inline = el => {
            const all = new Map();
            for (let i = 0; i < el.style.length; i++) { const name = el.style[i]; all.set(name, [el.style.getPropertyValue(name), el.style.getPropertyPriority(name)]); }
            return all;
          };
          // A popover is in the top layer, so no ancestor's transform, clip or stacking context reaches it. An unknown popover value acts as manual.
          // The popover's default look goes in a rule of no specificity, so a class the page adds in full screen still wins.
          let sheet = null, sheetRoot = null;
          const lift = el => {
            try {
              if (!(el instanceof HTMLElement) || typeof el.showPopover !== "function") return false;
              if (el.matches(":modal") || el.hasAttribute("popover") || el.localName === "dialog") return false;
              const computed = getComputedStyle(el), before = kept.map(name => [name, computed.getPropertyValue(name)]);
              el.setAttribute("popover", "hush");
              el.showPopover();
              if (!el.matches(":popover-open")) throw 0;
              const changed = before.filter(([name, value]) => computed.getPropertyValue(name) !== value);
              sheetRoot = el.getRootNode();
              sheet = new CSSStyleSheet();
              sheet.replaceSync(':where([popover="hush"]) {' + changed.map(([name, value]) => name + ":" + value).join(";") +
                '} :where([popover="hush"])::backdrop { background: #000 }');
              sheetRoot.adoptedStyleSheets = [...sheetRoot.adoptedStyleSheets, sheet];
              return true;
            } catch {
              lower(el);
              return false;
            }
          };
          const lower = el => {
            if (el.getAttribute("popover") === "hush") el.removeAttribute("popover");
            if (sheet) sheetRoot.adoptedStyleSheets = sheetRoot.adoptedStyleSheets.filter(one => one !== sheet);
            sheet = sheetRoot = null;
          };
          const dress = el => {
            if (el === document.documentElement) return;
            const undo = { attribute: el.getAttribute("style"), text: el.style.cssText, before: inline(el), lifted: false };
            undo.lifted = lift(el);
            for (const [name, value] of dressing) el.style.setProperty(name, value, "important");
            if (el.localName === "video") { el.style.setProperty("object-fit", "contain", "important"); el.style.setProperty("background", "#000", "important"); }
            if (isFrame(el)) el.style.setProperty("border", "0", "important");
            undo.after = inline(el);
            dressed = undo;
          };
          // Only the properties still holding our value go back, so a style the page wrote while in full screen stays.
          const undress = el => {
            const undo = dressed;
            dressed = null;
            if (el === document.documentElement || !undo) return;
            if (undo.lifted) lower(el);
            for (const [name, ours] of undo.after) {
              const was = undo.before.get(name);
              if (was && was[0] === ours[0] && was[1] === ours[1]) continue;
              if (el.style.getPropertyValue(name) !== ours[0] || el.style.getPropertyPriority(name) !== ours[1]) continue;
              if (was) el.style.setProperty(name, was[0], was[1]); else el.style.removeProperty(name);
            }
            if (el.style.cssText !== undo.text) return;
            if (undo.attribute === null) el.removeAttribute("style"); else el.setAttribute("style", undo.attribute);
          };
          // A page can remove the element or move it, which drops it from the top layer, so full screen ends or the popover comes back.
          const watch = new MutationObserver(() => {
            if (!current) return;
            if (!current.isConnected) return void leave(true);
            if (dressed?.lifted && !current.matches(":popover-open")) try { current.showPopover() } catch {}
          });
          const fire = (el, name) => {
            const target = el.isConnected ? el : document;
            for (const type of [name, "webkit" + name]) target.dispatchEvent(new Event(type, { bubbles: true, composed: true }));
          };
          const ask = what => new Promise(resolve => {
            if (isTop) {
              window.webkit?.messageHandlers?.hushFullScreen?.postMessage(what === "enter");
              return resolve(true);
            }
            const channel = new MessageChannel();
            const timer = setTimeout(() => resolve(false), 2000);
            channel.port1.onmessage = e => { clearTimeout(timer); resolve(e.data === true); };
            parent.postMessage({ [key]: what }, "*", [channel.port2]);
          });
          const tellFrame = el => { if (isFrame(el)) el.contentWindow?.postMessage({ [key]: "left" }, "*"); };
          const enter = async el => {
            if (current === el) return true;
            if (!(await ask("enter"))) return false;
            if (current) { undress(current); tellFrame(current); }
            current = el;
            dress(el);
            watch.disconnect();
            for (let root = el.getRootNode(); root; root = root.host?.getRootNode()) watch.observe(root, { childList: true, subtree: true });
            fire(el, "fullscreenchange");
            return true;
          };
          const leave = async tellUp => {
            const el = current;
            if (!el) return;
            current = null;
            watch.disconnect();
            undress(el);
            tellFrame(el);
            if (tellUp) await ask("exit");
            fire(el, "fullscreenchange");
          };
          async function request() {
            if (!(this instanceof Element) || !this.isConnected) throw new TypeError("The element is not in a document");
            if (navigator.userActivation && !navigator.userActivation.isActive) {
              fire(this, "fullscreenerror");
              throw new TypeError("Full screen needs a click or a key press");
            }
            if (!(await enter(this))) {
              fire(this, "fullscreenerror");
              throw new TypeError("Full screen was refused");
            }
          }
          async function exit() {
            if (!current) throw new TypeError("The document is not in full screen");
            await leave(true);
          }
          const sameOrigin = frame => { try { return !!frame.contentDocument } catch { return false } };
          addEventListener("message", e => {
            const what = e.data && typeof e.data === "object" ? e.data[key] : undefined;
            if (!what) return;
            e.stopImmediatePropagation();
            if (what === "left") { if (e.source === parent && current) leave(false); return; }
            const port = e.ports[0];
            if (!port) return;
            const frame = [...document.querySelectorAll("iframe, frame")].find(f => f.contentWindow === e.source);
            if (!frame) return port.postMessage(false);
            if (what === "enter") {
              const allowed = frame.hasAttribute("allowfullscreen") || /(^|;)\\s*fullscreen/.test(frame.getAttribute("allow") || "") || sameOrigin(frame);
              if (!allowed) return port.postMessage(false);
              enter(frame).then(ok => port.postMessage(ok));
            } else if (what === "exit") {
              (current === frame ? leave(true) : Promise.resolve()).then(() => port.postMessage(true));
            }
          }, true);
          addEventListener("keydown", e => { if (current && e.key === "Escape") leave(true); }, true);
          const getter = (proto, name, get) => Object.defineProperty(proto, name, { configurable: true, get });
          const method = (proto, name, value) => Object.defineProperty(proto, name, { configurable: true, writable: true, value });
          for (const name of ["fullscreenElement", "webkitFullscreenElement", "webkitCurrentFullScreenElement"]) getter(Document.prototype, name, function () { return this === document ? current : null });
          for (const name of ["fullscreen", "webkitIsFullScreen"]) getter(Document.prototype, name, function () { return this === document && current !== null });
          for (const name of ["fullscreenEnabled", "webkitFullscreenEnabled"]) getter(Document.prototype, name, () => true);
          for (const name of ["requestFullscreen", "webkitRequestFullscreen", "webkitRequestFullScreen"]) method(Element.prototype, name, request);
          for (const name of ["exitFullscreen", "webkitExitFullscreen", "webkitCancelFullScreen"]) method(Document.prototype, name, exit);
          method(HTMLVideoElement.prototype, "webkitEnterFullscreen", function () { request.call(this).catch(() => {}) });
          method(HTMLVideoElement.prototype, "webkitExitFullscreen", function () { if (current === this) leave(true) });
          getter(HTMLVideoElement.prototype, "webkitSupportsFullscreen", () => true);
          getter(HTMLVideoElement.prototype, "webkitDisplayingFullscreen", function () { return current === this });
          for (const proto of [Document.prototype, Element.prototype]) {
            for (const name of ["onfullscreenchange", "onfullscreenerror", "onwebkitfullscreenchange", "onwebkitfullscreenerror"]) {
              if (name in proto) continue;
              const handlers = new WeakMap();
              Object.defineProperty(proto, name, { configurable: true, get() { return handlers.get(this)?.fn ?? null }, set(fn) {
                const old = handlers.get(this);
                if (old) this.removeEventListener(name.slice(2), old.listener);
                handlers.delete(this);
                if (typeof fn !== "function") return;
                const listener = e => fn.call(this, e);
                handlers.set(this, { fn, listener });
                this.addEventListener(name.slice(2), listener);
              } });
            }
          }
          Object.defineProperty(window, key, { value: Object.freeze({ leave: () => leave(true) }) });
        })();
        """
}

// A configuration WebKit hands createWebView shares its opener's content controller, so one handler routes by web view.
@MainActor
final class PageMessages: NSObject, WKScriptMessageHandler {
    static let shared = PageMessages()
    static let fullScreen = "hushFullScreen"
    static let eval = "hushEval"

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == Self.eval { return HushPage.evalAnswered(message.body) }
        guard message.name == Self.fullScreen, message.frameInfo.isMainFrame, let on = message.body as? Bool,
              let page = (message.webView as? PageWebView)?.owner else { return }
        page.fullScreenAsked(on)
    }
}
