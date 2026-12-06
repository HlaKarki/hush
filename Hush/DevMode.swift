import Foundation
import HushCore

// Developer Mode's choices in devmode.json, shared by every Space.
@MainActor
final class DevMode {
    private let store: JSONStore<DevModeFile>
    var settings: DevModeFile { store.value }

    init(file: URL) {
        store = JSONStore(file: file, empty: DevModeFile())
    }

    func shows(_ host: String) -> Bool { settings.shows(host) }

    func toggle(_ host: String) {
        store.value = settings.toggled(host)
        store.save()
    }
}
