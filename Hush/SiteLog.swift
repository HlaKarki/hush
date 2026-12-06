import Foundation
import HushCore

// sites.json, the hosts the user used in each Space. It names where the user browses, so it lives beside the engine's profile.
@MainActor
final class SiteLog {
    private let store: JSONStore<SpaceSites>
    private var fills: [String: Task<Void, Never>] = [:]

    init(file: URL) {
        store = JSONStore(file: file, empty: SpaceSites(), pretty: false)
        store.value.prune(now: Date())
    }

    func note(_ url: URL?, in space: String) {
        guard let host = url.flatMap(SpaceSites.host(of:)), store.value.note(host, in: space, at: Date()) else { return }
        store.saveSoon()
    }

    // Sites the user used before sites.json existed are only in a profile's history, so the profile's first load reads it once
    // into the first of the Spaces on it. An import adds visits to a profile that already filled, so it asks again.
    func fill(_ group: [String], from profile: HushProfile, again: Bool = false) {
        guard let space = group.first else { return }
        if again {
            fills[space]?.cancel()
            fills[space] = nil
        }
        guard again || !group.contains(where: store.value.filled.contains), fills[space] == nil else { return }
        fills[space] = Task { [weak self] in
            let now = Date()
            let rows = await profile.searchHistory("", since: now.addingTimeInterval(-SpaceSites.keepDays * 86400))
            // Years of history is a lot of URLs to parse, so that runs off the main thread.
            let visits = await Task.detached {
                rows.compactMap { row in URL(string: row.url).flatMap(SpaceSites.host(of:)).map { (host: $0, last: row.last) } }
            }.value
            guard let self, !Task.isCancelled else { return }
            store.value.merge(visits, into: space, now: now)
            fills[space] = nil
            Log.line("sites: \(space) filled from \(rows.count) history rows in \(Int(Date().timeIntervalSince(now) * 1000)) ms")
            flush()
        }
    }

    func drop(_ space: String) {
        fills[space]?.cancel()
        fills[space] = nil
        store.value.drop(space)
        flush()
    }

    // A fill may still be reading a Space's history, so an answer waits for it.
    func settled() async -> SpaceSites {
        for fill in fills.values { await fill.value }
        return store.value
    }

    func flush() { store.save() }
}
