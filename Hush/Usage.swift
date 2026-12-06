import Foundation
import HushCore

// usage.json counts each menu command and button action per day, on this Mac only.
@MainActor
final class Usage {
    private let store: JSONStore<UsageCounts>
    var counts: UsageCounts { store.value }

    private static let dayFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format
    }()

    init(url: URL) {
        store = JSONStore(file: url, empty: UsageCounts(), pretty: false)
    }

    var today: [String: Int] { counts.days[Self.dayFormat.string(from: Date())] ?? [:] }

    func record(_ action: Selector) {
        store.value.add(NSStringFromSelector(action), day: Self.dayFormat.string(from: Date()))
        // A held key repeats its action, so the file goes out once 5 s after the first count.
        store.saveSoon()
    }

    func save() { store.save() }
}
