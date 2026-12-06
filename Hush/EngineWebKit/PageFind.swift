import AppKit
import os
import WebKit

extension HushPage {
    // WebKit's public find says only whether a match exists, so the count comes from its private find, which Safari uses,
    // and a WebKit without it reads 1 of 1 for any hit.
    func find(_ text: String, forward: Bool, done: @escaping (_ matches: Int, _ active: Int, _ marked: Bool) -> Void) {
        guard !text.isEmpty, let web else {
            stopFind()
            return done(0, 0, false)
        }
        let find = WebKitSPI.findString
        guard find.present else {
            let conf = WKFindConfiguration()
            conf.backwards = !forward
            conf.caseSensitive = false
            conf.wraps = true
            return web.find(text, configuration: conf) { [weak web] result in
                guard let web, result.matchFound else {
                    if let web { FindMark.clear(web) }
                    return done(0, 0, false)
                }
                FindMark.mark(web, text: text) { marked in done(1, 1, marked != nil) }
            }
        }
        let fresh = text != lastFind
        findDone = (text, forward, fresh, done)
        lastFind = text
        // _WKFindOptions: case insensitive 1, backwards 8, wrap around 16, determine match index 512.
        // The find indicator (64) is a window of its own and WebKit's highlight (128) paints over FindMark's, so both stay off.
        let options: UInt = 1 | 16 | 512 | (forward ? 0 : 8)
        // WebKit looks past the last match even for new text, where Chromium keeps a match the longer text still fits, so new text
        // starts at the last match. The web process takes both messages in order, and waiting on the script's answer let a later
        // keystroke's search run first.
        FindMark.prepare(web, fresh: fresh)
        typealias Call = @convention(c) (NSObject, Selector, NSString, UInt, UInt) -> Void
        find.imp(web, as: Call.self)?(web, find.selector, text as NSString, options, 1000)
    }


    func stopFind() {
        findDone = nil
        lastFind = ""
        findActive = 0
        guard let web else { return }
        FindMark.end(web)
        hideFind(web)
    }

    private func hideFind(_ web: WKWebView) {
        WebKitSPI.hideFindUI.call(web)
    }


    @objc(_webView:didFindMatches:forString:withMatchIndex:)
    func found(_ webView: WKWebView, matches: UInt, string: String, index: Int) {
        guard let ask = findDone, ask.text == string else { return }
        let count = Int(matches)
        guard count > 0 else {
            FindMark.clear(webView)
            return ask.done(0, 0, false)
        }
        // The reset that takes WebKit's mark off also drops its match index, so after the first step the index comes from
        // FindMark's own count of the matches, or from a step past the last one when its count differs from WebKit's.
        hideFind(webView)
        let step = ask.fresh ? ((0..<count).contains(index) ? index + 1 : 1)
            : ask.forward ? findActive % count + 1 : (findActive + count - 2) % count + 1
        FindMark.mark(webView, text: string) { [weak self] marked in
            guard let self, let now = self.findDone, now.text == string else { return }
            let active = marked.flatMap { $0.count == count && $0.index >= 0 ? $0.index + 1 : nil } ?? step
            self.findActive = active
            ask.done(count, active, marked != nil)
        }
    }

    @objc(_webView:didFailToFindString:)
    func notFound(_ webView: WKWebView, string: String) {
        guard let ask = findDone, ask.text == string else { return }
        FindMark.clear(webView)
        findActive = 0
        ask.done(0, 0, false)
    }
}
