import Foundation
import HushCore

// The Boosts in boosts.json, which every Space and every tab reads, so a site wears the same Boost wherever it opens.
@MainActor
final class Boosts {
    private let store: JSONStore<BoostList>
    var list: BoostList { store.value }

    init(file: URL) {
        store = JSONStore(file: file, empty: BoostList())
    }

    func set(_ css: String, js: String, on: Bool, for host: String) {
        let before = list
        store.value.set(css, js: js, on: on, for: host)
        if list != before { store.save() }
    }

    func boost(for host: String) -> BoostList.Boost? { list.boost(for: host) }
    func css(for host: String) -> String? { list.css(for: host) }
    func js(for host: String) -> String? { list.js(for: host) }
}
