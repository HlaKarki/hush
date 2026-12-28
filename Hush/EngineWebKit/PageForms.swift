import Foundation
import WebKit

// WebKit's interaction state brings back a page's history and scroll and only sometimes its typed text, so a script in
// Hush's world reads each frame's fields, and a view built from saved state fills them in again.
@MainActor
final class PageForms {
    static let handler = "hushForms"

    // Each frame's changed fields by frame path, as the frame last reported them.
    private var live: [String: [String: Any]] = [:]
    private var frames: [String: WKFrameInfo] = [:]
    private var restoring: [String: [String: Any]]?
    private var restoreSeen = false

    // A quit writes every page's fields into one file, so a page with more than this keeps none.
    private static let most = 2 << 20

    private static let byView = NSMapTable<WKWebView, PageForms>.weakToWeakObjects()

    private static let userScript = WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)

    static func add(to configuration: WKWebViewConfiguration) {
        let content = configuration.userContentController
        content.addUserScript(userScript)
        content.addScriptMessageHandler(FormMessages.shared, contentWorld: .defaultClient, name: handler)
    }

    func attach(_ view: WKWebView, restoring data: Data?) {
        live = [:]
        frames = [:]
        restoreSeen = false
        restoring = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String: Any]] }
        Self.byView.setObject(self, forKey: view)
    }

    func detach(_ view: WKWebView) {
        if Self.byView.object(forKey: view) === self { Self.byView.removeObject(forKey: view) }
        frames = [:]
    }

    // A frame the new view hasn't loaded yet still has its fields in the restore, so a quit right after a wake keeps them.
    var saved: Data? {
        var all = restoring ?? [:]
        for (path, frame) in live { all[path] = frame }
        // The top frame stays even with no field of its own, since its address says whether a restore still fits the page.
        let filled = all.filter { ($0.value["fields"] as? [String: Any])?.isEmpty == false }
        guard !filled.isEmpty else { return nil }
        all = all.filter { $0.key.isEmpty || filled[$0.key] != nil }
        guard let data = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys]), data.count <= Self.most else { return nil }
        return data
    }

    fileprivate static func heard(_ message: WKScriptMessage) -> Any? {
        guard let view = message.webView, let forms = byView.object(forKey: view), let body = message.body as? [String: Any],
              let path = body["frame"] as? String, path.count <= 64, let url = body["url"] as? String else { return nil }
        return forms.heard(body, path: path, url: url, from: message.frameInfo)
    }

    private func heard(_ body: [String: Any], path: String, url: String, from frame: WKFrameInfo) -> Any? {
        switch body["type"] as? String {
        case "hello":
            let kept = body["fields"] as? [String: Any]
            if path.isEmpty {
                // A page back from the page cache keeps its frames, so only a new document forgets the last one's.
                if kept == nil {
                    live = [:]
                    frames = [:]
                }
                // The first document after a restore is the restored one, so a later one or another address leaves the saved fields behind.
                if kept == nil, url != "about:blank" {
                    if restoreSeen || (restoring?[""]?["url"] as? String).map({ $0 != url }) == true { restoring = nil }
                    restoreSeen = true
                }
            }
            guard frames.count < 64 || frames[path] != nil else { return nil }
            frames[path] = frame
            live[path] = ["url": url, "fields": kept ?? [:]]
            guard kept == nil, let wanted = restoring?[path], wanted["url"] as? String == url else { return nil }
            // The fill lands a moment later, so a quit before it still keeps what the frame is about to get.
            live[path] = wanted
            return wanted["fields"]
        case "fields":
            guard var entry = live[path], entry["url"] as? String == url, let set = body["set"] as? [String: Any] else { return nil }
            var fields = entry["fields"] as? [String: Any] ?? [:]
            for (key, value) in set {
                if value is NSNull { fields[key] = nil } else if fields.count < 500 || fields[key] != nil { fields[key] = value }
            }
            entry["fields"] = fields
            live[path] = entry
            return nil
        default:
            return nil
        }
    }

    // A value a script set fires no event, so each frame reads its fields once more right before the view goes.
    func read(from view: WKWebView, within seconds: TimeInterval) async {
        let answers = await askAll(view, "const forms = \(PageDOM.own("__hushForms")); return forms ? JSON.stringify(forms.snapshot()) : null", within: seconds)
        for (path, answer) in answers {
            guard case .value(let reply) = answer, let text = reply as? String,
                  let snapshot = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  snapshot["frame"] as? String == path, let url = snapshot["url"] as? String,
                  let fields = snapshot["fields"] as? [String: Any] else { continue }
            live[path] = ["url": url, "fields": fields]
        }
    }

    // Nil means a frame gave no answer, as a hung page does, so the caller can't call the page clean.
    func edited(in view: WKWebView) async -> Bool? {
        let answers = await askAll(view, "return \(PageDOM.own("__hushForms"))?.edited() ?? false", within: 2)
        var edited = false
        for answer in answers.values {
            switch answer {
            case .silent: return nil
            case .value(let reply): if reply as? Bool == true { edited = true }
            case .gone: continue
            }
        }
        return edited
    }

    private enum Answer {
        case value(Any?)
        // A frame the page took out answers with an error, so it has nothing to say.
        case gone
        case silent
    }

    private func askAll(_ view: WKWebView, _ body: String, within seconds: TimeInterval) async -> [String: Answer] {
        // A page with no frame heard from yet is asked in its main frame, so a page that can't answer never reads as clean.
        let asked: [String: WKFrameInfo?] = frames.isEmpty ? ["": nil] : frames
        var answers: [String: Answer] = [:]
        return await Race.first(within: seconds, else: {
            for path in asked.keys where answers[path] == nil { answers[path] = .silent }
            return answers
        }, { done in
            for (path, frame) in asked {
                view.callQuietly(body, arguments: [:], in: frame ?? nil, in: .defaultClient) { result in
                    if case .success(let value) = result { answers[path] = .value(value) } else { answers[path] = .gone }
                    if answers.count == asked.count { done(answers) }
                }
            }
        })
    }

    // Never saved: a password field, a field whose autocomplete names a password, a one-time code or a card, and a field
    // or form with autocomplete off, which Chromium's session restore leaves out too.
    private static let script = """
        (() => {
          if (\(PageDOM.own("__hushForms"))) return;
          \(PageDOM.script)
          const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handler);
          if (!handler) return;
          const post = message => { try { return handler.postMessage(message) } catch (error) { return Promise.resolve(null) } };
          const frame = (() => {
            const path = [];
            try {
              for (let w = window; w.parent !== w; w = w.parent) {
                let i = 0;
                while (i < w.parent.frames.length && w.parent.frames[i] !== w) i++;
                path.unshift(i);
              }
            } catch (error) { path.unshift("?") }
            return path.join(".");
          })();
          const here = () => location.href.split("#")[0];
          const LIMIT = 262144;
          const PLAIN = new Set(["hidden", "file", "submit", "button", "reset", "image", "password"]);
          const SECRET = /\\b(current-password|new-password|one-time-code|cc-number|cc-csc|cc-exp|cc-exp-month|cc-exp-year)\\b/;
          const auto = el => (dom.call(el, "getAttribute", "autocomplete") || "").trim().toLowerCase();

          function kindOf(el) {
            if (el instanceof HTMLInputElement) {
              if (PLAIN.has(el.type)) return null;
              if (SECRET.test(auto(el)) || auto(el) === "off" || (el.form && auto(el.form) === "off")) return null;
              return el.type === "checkbox" || el.type === "radio" ? "check" : "text";
            }
            if (el instanceof HTMLTextAreaElement) return auto(el) === "off" || (el.form && auto(el.form) === "off") ? null : "text";
            if (el instanceof HTMLSelectElement) return "select";
            if (el instanceof HTMLElement && dom.call(el, "hasAttribute", "contenteditable") && dom.get(el, "isContentEditable") &&
                !dom.get(dom.get(el, "parentElement"), "isContentEditable")) return "editable";
            return null;
          }
          function fieldFor(node) {
            if (!(node instanceof Element)) return null;
            if (node instanceof HTMLInputElement || node instanceof HTMLTextAreaElement || node instanceof HTMLSelectElement) return node;
            if (node instanceof HTMLOptionElement) return node.closest("select");
            if (!dom.get(node, "isContentEditable")) return null;
            let host = node;
            for (let up; (up = dom.get(host, "parentElement")) && dom.get(up, "isContentEditable");) host = up;
            return host;
          }

          function nth(el) {
            const kind = dom.get(el, "localName");
            let i = 1;
            for (let s = dom.get(el, "previousElementSibling"); s; s = dom.get(s, "previousElementSibling")) if (dom.get(s, "localName") === kind) i++;
            return kind + ":nth-of-type(" + i + ")";
          }
          function pathIn(el) {
            const parts = [];
            for (let e = el; e; e = dom.get(e, "parentElement")) parts.unshift(nth(e));
            return parts.join(">");
          }
          function scopeKey(node) {
            const root = dom.call(node, "getRootNode");
            if (!(root instanceof ShadowRoot)) return "";
            return scopeKey(root.host) + (root.host.id ? "#" + root.host.id : pathIn(root.host)) + "::shadow|";
          }
          function formKey(form) {
            if (!form) return "";
            const id = dom.get(form, "id");
            if (id) return "form#" + id + "|";
            const name = dom.call(form, "getAttribute", "name");
            return name ? "form[" + name + "]|" : "form" + Array.prototype.indexOf.call(dom.get(document, "forms"), form) + "|";
          }
          function keyOf(el) {
            const scope = scopeKey(el), tag = dom.get(el, "localName"), kind = dom.get(el, "type");
            const type = tag + (el instanceof HTMLInputElement ? ":" + kind : "");
            const name = dom.call(el, "getAttribute", "name");
            if (name) {
              const form = dom.get(el, "form") || null;
              if (kind === "radio") return scope + formKey(form) + type + "|" + name + "=" + el.value;
              let i = 0;
              for (const peer of dom.call(dom.call(el, "getRootNode"), "querySelectorAll", tag + '[name="' + CSS.escape(name) + '"]')) {
                if (peer === el) break;
                if ((dom.get(peer, "form") || null) === form && dom.get(peer, "type") === kind) i++;
              }
              return scope + formKey(form) + type + "|" + name + "|" + i;
            }
            const id = dom.get(el, "id");
            if (id) return scope + "#" + id + "|" + type;
            return scope + "path|" + pathIn(el) + "|" + type;
          }

          function read(el, kind) {
            if (kind === "check") return el.checked;
            if (kind === "select") return el.multiple ? Array.from(el.selectedOptions, o => o.value) : el.value;
            return kind === "editable" ? dom.get(el, "innerHTML") : el.value;
          }
          function firstValue(el, kind) {
            if (kind === "check") return el.defaultChecked;
            if (kind === "select") {
              const picked = Array.from(el.options).filter(o => o.defaultSelected).map(o => o.value);
              return el.multiple ? picked : (picked[0] ?? (el.options[0] ? el.options[0].value : ""));
            }
            return kind === "editable" ? null : el.defaultValue;
          }
          const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
          const fits = value => typeof value !== "string" || value.length <= LIMIT;

          // What a field held before the first edit Hush saw, so an edit is a change from that, whatever the DOM calls default.
          const baseline = new WeakMap();
          const touched = new WeakSet();
          // A click() on a checkbox fires trusted events, so Hush's own writes are kept out of touched.
          let writing = false;
          function see(el, after) {
            if (baseline.has(el)) return;
            const kind = kindOf(el);
            if (kind) baseline.set(el, after ? firstValue(el, kind) : read(el, kind));
          }

          const FIELD = "input,textarea,select,[contenteditable]";
          function* fields(root) {
            const walker = dom.call(document, "createTreeWalker", root, NodeFilter.SHOW_ELEMENT);
            for (let n = walker.nextNode(); n; n = walker.nextNode()) {
              if (dom.call(n, "matches", FIELD)) yield n;
              const shadow = dom.get(n, "shadowRoot");
              if (shadow) yield* fields(shadow);
            }
          }

          function entryOf(el, kind) {
            const value = read(el, kind);
            const first = baseline.has(el) ? baseline.get(el) : firstValue(el, kind);
            return same(value, first) || !fits(value) ? null : { kind, value };
          }
          function snapshot() {
            const out = {};
            let count = 0;
            for (const el of fields(document)) {
              const kind = kindOf(el);
              // An editable has no default to compare with, so one Hush never saw change is left out.
              if (!kind || (kind === "editable" && !baseline.has(el))) continue;
              const entry = entryOf(el, kind);
              if (entry && count++ < 500) out[keyOf(el)] = entry;
            }
            return { frame, url: here(), fields: out };
          }
          // A field Hush never saves, like a password, still counts as an edit, so its page stays awake.
          function edited() {
            for (const el of fields(document)) {
              if (!touched.has(el)) continue;
              const kind = kindOf(el);
              if (kind ? !same(read(el, kind), baseline.get(el)) : el.value !== el.defaultValue) return true;
            }
            return false;
          }

          const pending = new Map();
          const late = new Set();
          let soon = 0, later = 0;
          function flush() {
            soon = 0;
            if (!pending.size) return;
            post({ type: "fields", frame, url: here(), set: Object.fromEntries(pending) });
            pending.clear();
          }
          // A rich editor's or a long draft's whole content is too much to send on each key, so it waits for a pause.
          function flushLate() {
            later = 0;
            for (const el of late) {
              const kind = kindOf(el);
              if (kind && dom.get(el, "isConnected")) pending.set(keyOf(el), entryOf(el, kind));
            }
            late.clear();
            flush();
          }
          function record(el) {
            const kind = kindOf(el);
            if (!kind) return;
            see(el, true);
            if (kind === "editable" || (kind === "text" && el.value.length > 2000)) {
              late.add(el);
              clearTimeout(later);
              later = setTimeout(flushLate, 300);
              return;
            }
            pending.set(keyOf(el), entryOf(el, kind));
            // A newly checked radio unchecks the others with no event, so the whole group is sent.
            if (el.type === "radio" && el.name) {
              for (const peer of dom.call(dom.call(el, "getRootNode"), "querySelectorAll", 'input[type=radio][name="' + CSS.escape(el.name) + '"]')) {
                if ((peer.form || null) !== (el.form || null) || !kindOf(peer)) continue;
                see(peer, true);
                pending.set(keyOf(peer), entryOf(peer, "check"));
              }
            }
            if (!soon) soon = setTimeout(flush, 0);
          }

          for (const type of ["focusin", "mousedown", "keydown", "beforeinput"]) {
            addEventListener(type, event => {
              const el = fieldFor(event.composedPath()[0]);
              if (el) see(el, false);
            }, true);
          }
          for (const type of ["input", "change"]) {
            addEventListener(type, event => {
              const el = fieldFor(event.composedPath()[0]);
              if (!el) return;
              if (event.isTrusted && !writing) touched.add(el);
              if (!kindOf(el)) return;
              see(el, true);
              record(el);
            }, true);
          }

          let want = null;
          const filled = new Map();
          const waiting = new Set();
          let observer = null;

          function write(el, entry) {
            writing = true;
            try {
              if (entry.kind === "check") {
                if (el.checked !== entry.value && !(el.type === "radio" && !entry.value)) el.click();
                return;
              }
              if (entry.kind === "select") {
                if (el.multiple) for (const o of el.options) o.selected = entry.value.includes(o.value);
                else el.value = entry.value;
              } else if (entry.kind === "editable") dom.set(el, "innerHTML", entry.value);
              else el.value = entry.value;
              dom.call(el, "dispatchEvent", new Event("input", { bubbles: true, composed: true }));
              dom.call(el, "dispatchEvent", new Event("change", { bubbles: true }));
            } finally { writing = false }
          }
          // A textarea, select or editable gets its children after it is inserted, so it waits until the parser has moved past it.
          function parsed(el) {
            if (el instanceof HTMLInputElement || dom.get(document, "readyState") !== "loading") return true;
            if (dom.call(el, "getRootNode") instanceof ShadowRoot) return true;
            for (let n = el; n; n = dom.get(n, "parentNode")) if (dom.get(n, "nextSibling")) return true;
            return false;
          }
          function tryFill(el) {
            if (!want || !want.size) return;
            const kind = kindOf(el);
            if (!kind) return;
            const key = keyOf(el);
            const entry = want.get(key);
            if (!entry || entry.kind !== kind) return;
            if (!parsed(el)) { waiting.add(el); return }
            waiting.delete(el);
            want.delete(key);
            see(el, false);
            write(el, entry);
            filled.set(key, entry);
          }
          function scan(root) {
            if (root instanceof Element && dom.call(root, "matches", FIELD)) tryFill(root);
            for (const el of fields(root)) tryFill(el);
          }
          function again() {
            for (const el of [...waiting]) tryFill(el);
            if (!filled.size) return;
            for (const el of fields(document)) {
              const kind = kindOf(el);
              if (!kind || touched.has(el)) continue;
              const entry = filled.get(keyOf(el));
              if (entry && entry.kind === kind && !same(read(el, kind), entry.value)) write(el, entry);
            }
          }
          function restore(saved) {
            if (want || !saved || typeof saved !== "object") return;
            want = new Map(Object.entries(saved));
            if (!want.size) return;
            observer = new MutationObserver(records => {
              for (const record of records) for (const node of record.addedNodes) if (node instanceof Element) scan(node);
              for (const el of [...waiting]) tryFill(el);
            });
            observer.observe(document, { childList: true, subtree: true });
            scan(document);
            // A page can reset its fields as it loads, so the fill runs again unless the user has touched the field by then.
            const settle = () => {
              again();
              setTimeout(() => { again(); observer.disconnect(); observer = null }, 1000);
            };
            const state = dom.get(document, "readyState");
            if (state === "loading") dom.call(document, "addEventListener", "DOMContentLoaded", () => { scan(document); again() }, { once: true });
            if (state === "complete") settle(); else addEventListener("load", settle, { once: true });
          }

          window.__hushForms = { snapshot, edited };
          post({ type: "hello", frame, url: here() }).then(restore, () => {});
          addEventListener("pageshow", event => {
            if (event.persisted) post({ type: "hello", frame, url: here(), fields: snapshot().fields });
          }, true);
        })();
        """
}

// A configuration WebKit hands createWebView shares its opener's content controller, so one handler routes by web view.
@MainActor
private final class FormMessages: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = FormMessages()

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        replyHandler(PageForms.heard(message), nil)
    }
}
