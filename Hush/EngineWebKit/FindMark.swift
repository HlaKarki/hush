import WebKit

// WebKit paints its active match last, in the system's find yellow, and only its find UI's reset takes that mark off, so Hush
// resets WebKit's find after each step and paints the matches itself with highlights in Chromium's colors.
@MainActor
enum FindMark {
    static let all = "hush-find"
    static let active = "hush-find-active"

    // A user sheet stays out of the page's styleSheets, and its !important rules beat a page's own styles for the names.
    static func add(to conf: WKWebViewConfiguration) {
        guard let sheet else { return }
        WebKitSPI.addUserStyleSheet.send(conf.userContentController, sheet)
    }

    private static let sheet: NSObject? = {
        let made = NSSelectorFromString("initWithSource:forMainFrameOnly:")
        let cls: AnyClass? = NSClassFromString("_WKUserStyleSheet")
        guard WebKitSPI.check(cls?.instancesRespond(to: made) == true, "_WKUserStyleSheet", "find marks don't paint"), let cls,
              let raw = (cls as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject else { return nil }
        let css = "::highlight(\(all)) { background-color: #ffff00 !important; color: #000 !important; }"
            + " ::highlight(\(active)) { background-color: #ff9632 !important; color: #000 !important; }"
        typealias Make = @convention(c) (AnyObject, Selector, NSString, Bool) -> Unmanaged<NSObject>
        return unsafeBitCast(raw.method(for: made), to: Make.self)(raw, made, css as NSString, false).takeRetainedValue()
    }()

    // WebKit's find starts from the selection, so the kept match goes back as the selection before each step.
    static func prepare(_ web: WKWebView, fresh: Bool) {
        web.callQuietly(prepareScript, arguments: ["fresh": fresh], in: nil, in: .defaultClient) { _ in }
    }

    // Answers the match count and the active match's place among them, or nil when the script can't read them.
    static func mark(_ web: WKWebView, text: String, done: @escaping ((count: Int, index: Int)?) -> Void) {
        web.callQuietly(markScript, arguments: ["text": text], in: nil, in: .defaultClient) { result in
            switch result {
            case .success(let value as [NSNumber]) where value.count == 2:
                return done((value[0].intValue, value[1].intValue))
            case .success(let value):
                Log.line("find mark answered no count but \(type(of: value))")
            case .failure(let error):
                // The error's text can quote the page's own, so the line keeps only its domain and code.
                let error = error as NSError
                Log.line("find mark answered no count: \(error.domain) \(error.code)")
            }
            done(nil)
        }
    }

    // WebKit drops the page's selection when the page gives up focus, where Chromium keeps it and starts its next find there, so the selection is kept for the find first.
    static func keep(_ web: WKWebView) {
        web.callQuietly(keepScript, in: nil, in: .defaultClient) { _ in }
    }

    static func clear(_ web: WKWebView) {
        web.callQuietly(clearScript, arguments: ["end": false], in: nil, in: .defaultClient) { _ in }
    }

    // Chromium leaves the active match selected when find ends, so the kept match becomes the selection again.
    static func end(_ web: WKWebView) {
        web.callQuietly(clearScript, arguments: ["end": true], in: nil, in: .defaultClient) { _ in }
    }

    // The documents are the page and the frames it can reach, since a cross-site frame's document is out of the main frame's reach.
    private static let documents = """
        const documents = [];
        const visit = doc => {
          documents.push(doc);
          for (const frame of dom.call(doc, "querySelectorAll", "iframe, frame")) {
            let inner = null;
            try { inner = frame.contentDocument; } catch {}
            if (inner) visit(inner);
          }
        };
        visit(document);
        """

    // WebKit's find selects in the frame it focuses, so the active match lives in the deepest focused frame.
    private static let focused = """
        let focused = document;
        for (;;) {
          const element = dom.get(focused, "activeElement");
          let inner = null;
          if (/^I?FRAME$/.test(dom.get(element, "tagName"))) { try { inner = element.contentDocument; } catch {} }
          if (!inner) break;
          focused = inner;
        }
        """

    // A click in the page leaves a selection there, and the next step then starts from the click as in Chromium.
    private static let prepareScript = """
          \(PageDOM.script)
          \(focused)
          const kept = \(PageDOM.own("hushFindKept")), start = kept?.startContainer, selection = dom.call(focused, "getSelection");
          if (kept && selection && !selection.rangeCount && dom.get(start, "isConnected") && dom.get(start, "ownerDocument") === focused) selection.addRange(kept);
          if (fresh && selection && selection.rangeCount) selection.collapseToStart();
          return true;
        """

    // A find in progress has moved its match out of the selection already, so an empty selection leaves the kept match alone.
    private static let keepScript = """
          \(PageDOM.script)
          \(focused)
          const selection = dom.call(focused, "getSelection");
          if (selection && selection.rangeCount) globalThis.hushFindKept = selection.getRangeAt(0).cloneRange();
          return true;
        """

    // The selection would paint over the active highlight, so the match moves out of the selection into hushFindKept.
    private static let markScript = """
          const fold = s => s.replace(/\\s+/g, " ").toLowerCase();
          const wanted = fold(text);
          \(PageDOM.script)
          \(documents)
          \(focused)
          const selection = dom.call(focused, "getSelection");
          const current = selection && selection.rangeCount && fold(selection.toString()) === wanted ? selection.getRangeAt(0).cloneRange() : null;
          globalThis.hushFindKept = current;
          if (current) selection.removeAllRanges();
          let count = 0, index = -1;
          for (const doc of documents) {
            const view = dom.get(doc, "defaultView");
            if (!view || !view.CSS || !view.CSS.highlights) continue;
            const ranges = [], seen = new Map();
            const shown = element => {
              if (!seen.has(element)) seen.set(element, !/^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE|TEXTAREA|TITLE)$/.test(dom.get(element, "tagName")) && dom.call(element, "checkVisibility", { visibilityProperty: true }));
              return seen.get(element);
            };
            const walk = dom.call(doc, "createTreeWalker", dom.get(doc, "body") || dom.get(doc, "documentElement"), NodeFilter.SHOW_TEXT);
            while (count < 1000 && walk.nextNode()) {
              const node = walk.currentNode, data = node.data, lower = data.toLowerCase(), parent = dom.get(node, "parentElement");
              if (!parent || !shown(parent) || lower.length !== data.length) continue;
              let folded = "";
              const at = [];
              for (let i = 0; i < lower.length; i++) {
                const space = /\\s/.test(lower[i]);
                if (space && folded.endsWith(" ")) continue;
                folded += space ? " " : lower[i];
                at.push(i);
              }
              for (let i = folded.indexOf(wanted); i >= 0 && count < 1000; i = folded.indexOf(wanted, i + 1)) {
                const range = dom.call(doc, "createRange");
                range.setStart(node, at[i]);
                range.setEnd(node, at[i + wanted.length - 1] + 1);
                const overlaps = doc === focused && current && range.compareBoundaryPoints(Range.END_TO_START, current) < 0 && range.compareBoundaryPoints(Range.START_TO_END, current) > 0;
                if (overlaps && index < 0) index = count;
                if (!overlaps) ranges.push(range);
                count++;
              }
            }
            view.CSS.highlights.set("\(all)", new view.Highlight(...ranges));
            if (doc === focused && current) {
              const mark = new view.Highlight(current);
              mark.priority = 1;
              view.CSS.highlights.set("\(active)", mark);
            } else {
              view.CSS.highlights.delete("\(active)");
            }
          }
          return [count, index];
        """

    private static let clearScript = """
          \(PageDOM.script)
          \(documents)
          for (const doc of documents) {
            const highlights = dom.get(doc, "defaultView")?.CSS?.highlights;
            if (highlights) { highlights.delete("\(all)"); highlights.delete("\(active)"); }
          }
          const kept = \(PageDOM.own("hushFindKept")), start = kept?.startContainer;
          if (end) {
            globalThis.hushFindKept = null;
            const selection = dom.get(start, "isConnected") ? dom.call(dom.get(start, "ownerDocument"), "getSelection") : null;
            if (selection && !selection.rangeCount) selection.addRange(kept);
          }
          return true;
        """
}
