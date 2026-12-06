import Foundation
import HushCore

// The zaps in zaps.json, which every Space and every tab reads, so a site hides the same parts wherever it opens.
@MainActor
final class Zaps {
    private let store: JSONStore<ZapList>
    var list: ZapList { store.value }

    init(file: URL) {
        store = JSONStore(file: file, empty: ZapList())
    }

    func add(_ selector: String, for host: String) {
        store.value.add(selector, for: host)
        store.save()
    }

    func undo(for host: String) -> String? {
        guard let selector = store.value.undo(for: host) else { return nil }
        store.save()
        return selector
    }

    func count(for host: String) -> Int { list.selectors(for: host).count }

    func css(for host: String) -> String? {
        let selectors = list.selectors(for: host)
        return selectors.isEmpty ? nil : ZapList.css(selectors)
    }
}
