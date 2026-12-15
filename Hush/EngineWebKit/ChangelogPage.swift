import Foundation
import HushCore
import WebKit

@MainActor
final class ChangelogPage: NSObject, WKURLSchemeHandler {
    static let host = "changelog"

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, url.host() == Self.host, task.request.mainDocumentURL == url else {
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        let markdown = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        let body = Data(Self.html(Changelog.parse(markdown ?? "")).utf8)
        let headers = ["Content-Type": "text/html; charset=utf-8", "Content-Length": String(body.count), "Cache-Control": "no-store",
                       "Content-Security-Policy": Self.policy, "X-Frame-Options": "DENY"]
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            return task.didFailWithError(URLError(.cannotParseResponse))
        }
        task.didReceive(response)
        task.didReceive(body)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    private static let policy = "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"

    static func html(_ lines: [ChangelogLine]) -> String {
        var parts: [String] = []
        var release: String?
        var kind: String?
        var group: String?
        var open = false
        func closeList() {
            if open { parts.append("</ul>") }
            open = false
        }
        for line in lines {
            if line.release != release {
                closeList()
                release = line.release
                kind = nil
                group = nil
                parts.append("<h2>\(HTML.escape(day(line.release)))</h2>")
            }
            if line.kind != kind {
                closeList()
                kind = line.kind
                group = nil
                if !line.kind.isEmpty { parts.append("<h3>\(HTML.escape(line.kind))</h3>") }
            }
            if line.group != group {
                closeList()
                group = line.group
                if let title = line.group { parts.append("<p class=\"group\">\(HTML.escape(title))</p>") }
            }
            if !open {
                parts.append("<ul>")
                open = true
            }
            parts.append("<li>\(inline(line.text))</li>")
        }
        closeList()
        let note = lines.isEmpty ? "<p class=\"note\">This build has no changelog.</p>" : ""
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        <meta name="viewport" content="width=device-width">
        <meta name="referrer" content="no-referrer">
        <title>What's New in Hush</title>
        <style>
        :root { color-scheme: light dark; --text: #1d1d1f; --dim: #6e6e73; --code: rgba(0, 0, 0, 0.06); --back: #ffffff; }
        @media (prefers-color-scheme: dark) {
          :root { --text: #f5f5f7; --dim: #a1a1a6; --code: rgba(255, 255, 255, 0.1); --back: #1c1c1e; }
        }
        body { margin: 0; font: 13px/1.4 -apple-system, system-ui, sans-serif; color: var(--text); background: var(--back); }
        main { max-width: 720px; margin: 0 auto; padding: 48px 24px 64px; }
        h1 { margin: 0 10px 2px; font-size: 22px; font-weight: 600; }
        h2 { margin: 32px 10px 6px; font-size: 15px; font-weight: 600; }
        h3 { margin: 18px 10px 4px; font-size: 12px; font-weight: 600; color: var(--dim); }
        .group { margin: 12px 10px 2px; font-weight: 600; }
        .note { margin: 0 10px; color: var(--dim); }
        ul { margin: 4px 0; padding: 0 10px 0 30px; }
        li { padding: 3px 0; }
        code { padding: 1px 4px; border-radius: 4px; background: var(--code); font: 12px ui-monospace, SFMono-Regular, Menlo, monospace; }
        </style>
        </head>
        <body>
        <main>
        <h1>What's New in Hush</h1>
        \(note)
        \(parts.joined(separator: "\n"))
        </main>
        </body>
        </html>
        """
    }

    // A release names a day, so it parses and prints in UTC and can't move a day in the user's time zone.
    private static func day(_ release: String) -> String {
        let utc = TimeZone(identifier: "UTC")!
        guard let date = try? Date(release, strategy: Date.ISO8601FormatStyle(timeZone: utc).year().month().day()) else { return release }
        return date.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: utc))
    }

    private static func inline(_ text: String) -> String {
        HTML.escape(text).replacingOccurrences(of: "`([^`]+)`", with: "<code>$1</code>", options: .regularExpression)
    }
}
