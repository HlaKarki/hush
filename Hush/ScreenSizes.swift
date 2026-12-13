import Foundation
import HushCore

// The sizes the person saved in screensizes.json, one list for every site and Space.
@MainActor
final class ScreenSizeStore {
    private let store: JSONStore<ScreenSizesFile>
    private let bars = NSHashTable<ScreenBar>.weakObjects()
    var saved: [ScreenSize] { store.value.sizes }
    // The size the mode opens at, kept for this launch only. Phone is the first.
    var last = ScreenSizes.devices[0].size

    init(file: URL) {
        store = JSONStore(file: file, empty: ScreenSizesFile())
    }

    func follow(_ bar: ScreenBar) { bars.add(bar) }

    @discardableResult
    func save(_ size: ScreenSize) -> Bool {
        let next = store.value.saving(size)
        return change(to: next)
    }

    @discardableResult
    func remove(_ size: ScreenSize) -> Bool {
        change(to: store.value.removing(size))
    }

    private func change(to next: ScreenSizesFile) -> Bool {
        guard next != store.value else { return false }
        store.value = next
        store.save()
        for bar in bars.allObjects { bar.reloadList() }
        return true
    }
}
