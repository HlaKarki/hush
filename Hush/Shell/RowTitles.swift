import Foundation
import HushCore

// A row's title changes only with its tab's name, title or address, so a refresh reuses the last one and parses nothing.
@MainActor
final class RowTitles {
    private struct Entry {
        let name: String?
        let title: String
        let url: String
        let shown: String
    }

    private var kept: [String: Entry] = [:]
    private var used: Set<String> = []

    func title(of tab: Tab) -> String {
        used.insert(tab.id)
        if let entry = kept[tab.id], entry.name == tab.name, entry.title == tab.title, entry.url == tab.url { return entry.shown }
        let shown = tab.rowTitle
        kept[tab.id] = Entry(name: tab.name, title: tab.title, url: tab.url, shown: shown)
        return shown
    }

    // Titles of tabs no row asked about since the last sweep belong to tabs that left the list.
    func sweep() {
        if kept.count != used.count { kept = kept.filter { used.contains($0.key) } }
        used.removeAll(keepingCapacity: true)
    }
}
