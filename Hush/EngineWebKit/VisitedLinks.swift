import AppKit
import HushCore

// WebKit draws a link visited only from the store a page's configuration names, so each profile keeps its own, and a private one's starts empty.
@MainActor
enum VisitedLinks {
    // WebKit takes links only on the main thread, and this many take it about a millisecond.
    private static let slice = 4096

    static func empty() -> NSObject? {
        let made = (NSClassFromString("_WKVisitedLinkStore") as? NSObject.Type)?.init()
        _ = WebKitSPI.check(made != nil, "_WKVisitedLinkStore", "a visited link shows as unvisited")
        return made
    }

    // The window that shows gets its turns between the slices, so a large history never holds it.
    static func seeded(with pages: [VisitedPage], name: String) async -> NSObject? {
        let store = empty()
        var longest: TimeInterval = 0
        for start in stride(from: 0, to: pages.count, by: slice) {
            if start > 0 { await Task.yield() }
            let began = CACurrentMediaTime()
            if let store {
                for page in pages[start..<min(start + slice, pages.count)] { WebKitSPI.addVisitedLink.send(store, page.url) }
            }
            longest = max(longest, CACurrentMediaTime() - began)
        }
        // The bench reads the hold from this line, so keep its words.
        Log.line("history of \(name): longest hold \(String(format: "%.1f", longest * 1000)) ms, \(pages.count) pages, their links in slices of \(slice)")
        return store
    }
}
