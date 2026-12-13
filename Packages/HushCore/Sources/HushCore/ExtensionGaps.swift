import Foundation

public enum ExtensionGaps {
    private struct Gap {
        enum Kind { case permission, key }
        let ask: String
        let kind: Kind
        let line: String
    }

    // An ask joins this table by hand after Hush's Chrome face and WebKit are shown to lack it, so an ask that isn't here warns of nothing.
    private static let table: [Gap] = [
        Gap(ask: "debugger", kind: .permission, line: "It attaches a debugger to pages, which Hush can't do, so its page inspection won't work."),
        Gap(ask: "desktopCapture", kind: .permission, line: "It records the screen, which Hush can't do, so recording won't work."),
        Gap(ask: "tabCapture", kind: .permission, line: "It records a tab, which Hush can't do, so recording won't work."),
        Gap(ask: "downloads", kind: .permission, line: "It manages downloads, which Hush doesn't let extensions do, so its download features won't work."),
        Gap(ask: "history", kind: .permission, line: "It reads browsing history, which Hush doesn't give extensions, so its history features won't work."),
        Gap(ask: "bookmarks", kind: .permission, line: "It reads bookmarks, and Hush has none, so its bookmark features won't work."),
        Gap(ask: "proxy", kind: .permission, line: "It changes the proxy, which Hush doesn't let extensions do, so it won't route your traffic."),
        Gap(ask: "identity", kind: .permission, line: "It signs in through Chrome's account, which Hush lacks, so its Google sign-in may not work."),
        Gap(ask: "side_panel", kind: .key, line: "It shows in Chrome's side panel, which Hush lacks, so that panel won't open."),
        Gap(ask: "devtools_page", kind: .key, line: "It adds a panel to Chrome's developer tools, which Hush lacks, so that panel won't show."),
        Gap(ask: "chrome_url_overrides", kind: .key, line: "It replaces the new tab page, which Hush doesn't allow, so that page won't show."),
    ]

    public static func lines(permissions: [String], keys: [String]) -> [String] {
        let asked = Set(permissions)
        let present = Set(keys)
        var lines: [String] = []
        for gap in table {
            let hit = gap.kind == .permission ? asked.contains(gap.ask) : present.contains(gap.ask)
            if hit, !lines.contains(gap.line) { lines.append(gap.line) }
        }
        return lines
    }
}
