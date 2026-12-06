import Foundation
import HushCore

// One JSON file that holds one value, loaded at launch and saved on every change. An unreadable file moves aside first.
@MainActor
final class JSONStore<Value: Codable> {
    let file: URL
    var value: Value
    private let pretty: Bool
    private var pending: DispatchWorkItem?

    init(file: URL, empty: Value, pretty: Bool = true) {
        self.file = file
        self.pretty = pretty
        value = empty
        let read = JSONFile.read(Value.self, from: file)
        if let loaded = read.value { value = loaded }
        if let aside = read.aside, let error = read.error {
            Log.line("\(file.lastPathComponent) unreadable: \(error). The old file is at \(aside.path)")
        }
    }

    func save() {
        pending?.cancel()
        pending = nil
        do { try JSONFile.write(value, to: file, pretty: pretty) } catch { Log.line("FAIL \(file.lastPathComponent) write failed: \(error)") }
    }

    // A burst of changes goes out once, after the first one waits this long.
    func saveSoon(after seconds: TimeInterval = 5) {
        guard pending == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.save() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
