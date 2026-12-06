import Foundation
import HushCore
import WebKit

// WebKit has no page for a profile's history, so Hush serves its own at hush://history from the profile of the tab that asks.
@MainActor
final class HistoryPage: NSObject, WKURLSchemeHandler {
    static let host = "history"
    static let limit = 500

    private weak var profile: HushProfile?
    private var running: Set<ObjectIdentifier> = []

    init(_ profile: HushProfile) { self.profile = profile }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        // A site could frame the page or fetch it, so only a tab's own address gets an answer.
        guard let url = task.request.url, url.host() == Self.host, task.request.mainDocumentURL == url, let profile else {
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        let id = ObjectIdentifier(task)
        running.insert(id)
        Task {
            let rows = await profile.searchHistory("", limit: Self.limit + 1)
            // WebKit raises on an answer to a task it stopped, so a stopped one gets none.
            guard self.running.remove(id) != nil else { return }
            let body = Data(Self.html(rows, now: Date()).utf8)
            let headers = ["Content-Type": "text/html; charset=utf-8", "Content-Length": String(body.count), "Cache-Control": "no-store",
                           "Content-Security-Policy": Self.policy, "X-Frame-Options": "DENY"]
            guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
                return task.didFailWithError(URLError(.cannotParseResponse))
            }
            task.didReceive(response)
            task.didReceive(body)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        running.remove(ObjectIdentifier(task))
    }

    private static let policy = "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"

    static func html(_ found: [HistoryRow], now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let rows = found.prefix(limit)
        let clock = DateFormatter()
        clock.locale = locale
        clock.calendar = calendar
        clock.timeZone = calendar.timeZone
        clock.dateStyle = .none
        clock.timeStyle = .short
        var parts: [String] = []
        var day: Date?
        for row in rows {
            let start = calendar.startOfDay(for: row.last)
            if start != day {
                day = start
                parts.append("<h2>\(HTML.escape(heading(start, now: now, calendar: calendar, locale: locale)))</h2>")
            }
            let url = URL(string: row.url)
            var host = url?.host() ?? ""
            if host.lowercased().hasPrefix("www.") { host.removeFirst(4) }
            if let port = url?.port { host += ":\(port)" }
            let title = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
            parts.append("""
            <a class="row" href="\(HTML.escape(row.url))"><time>\(HTML.escape(clock.string(from: row.last)))</time>\
            <span class="title">\(HTML.escape(title.isEmpty ? row.url : title))</span><span class="host">\(HTML.escape(host))</span></a>
            """)
        }
        let note: String
        if rows.isEmpty {
            note = "No pages yet. The pages you visit in this Space's profile show here."
        } else if found.count > limit {
            note = "The newest \(limit) pages, by last visit"
        } else {
            note = rows.count == 1 ? "1 page" : "\(rows.count) pages, newest first"
        }
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        <meta name="viewport" content="width=device-width">
        <meta name="referrer" content="no-referrer">
        <title>History</title>
        <style>
        :root { color-scheme: light dark; --text: #1d1d1f; --dim: #6e6e73; --hover: rgba(0, 0, 0, 0.05); --back: #ffffff; }
        @media (prefers-color-scheme: dark) {
          :root { --text: #f5f5f7; --dim: #a1a1a6; --hover: rgba(255, 255, 255, 0.08); --back: #1c1c1e; }
        }
        body { margin: 0; font: 13px/1.4 -apple-system, system-ui, sans-serif; color: var(--text); background: var(--back); }
        main { max-width: 720px; margin: 0 auto; padding: 48px 24px 64px; }
        h1 { margin: 0 10px 2px; font-size: 22px; font-weight: 600; }
        .note { margin: 0 10px; color: var(--dim); }
        h2 { margin: 28px 10px 6px; font-size: 12px; font-weight: 600; color: var(--dim); }
        .row { display: grid; grid-template-columns: 68px minmax(0, 1fr) minmax(0, auto); gap: 12px; align-items: baseline;
               padding: 7px 10px; border-radius: 8px; color: inherit; text-decoration: none; }
        .row:hover { background: var(--hover); }
        .row:focus-visible { outline: 2px solid Highlight; outline-offset: -2px; }
        time { color: var(--dim); font-variant-numeric: tabular-nums; white-space: nowrap; }
        .title, .host { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        .title { font-weight: 500; }
        .host { max-width: 240px; color: var(--dim); }
        </style>
        </head>
        <body>
        <main>
        <h1>History</h1>
        <p class="note">\(HTML.escape(note))</p>
        \(parts.joined(separator: "\n"))
        </main>
        </body>
        </html>
        """
    }

    private static func heading(_ day: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let today = calendar.startOfDay(for: now)
        if day == today { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), day == yesterday { return "Yesterday" }
        let date = DateFormatter()
        date.locale = locale
        date.calendar = calendar
        date.timeZone = calendar.timeZone
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        date.setLocalizedDateFormatFromTemplate(sameYear ? "EEEEMMMMd" : "EEEEMMMMdyyyy")
        return date.string(from: day)
    }
}

extension HushPage {
    // The page is drawn once from the profile's rows, so a delete reloads an open one to show what is left.
    func refreshHistoryPage() {
        guard web != nil, let url, url.scheme == OwnPages.scheme, url.host() == HistoryPage.host else { return }
        reload()
    }
}
