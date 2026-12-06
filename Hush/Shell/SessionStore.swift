import Foundation
import HushCore

@MainActor
final class SessionStore {
    var file = TabsFile()
    let url: URL
    private let collect: () -> Void
    private var scheduled = false
    private let writer = DispatchQueue(label: "hush.tabs.writer", qos: .utility)

    init(url: URL, collect: @escaping () -> Void) {
        self.url = url
        self.collect = collect
    }

    func load(backups: URL) {
        let loaded = TabStore.load(from: url)
        file = loaded.file
        guard let problem = loaded.problem else {
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            do {
                try TabStore.backUp(url, into: backups, today: Date())
            } catch {
                Log.line("FAIL tabs.json backup failed: \(error)")
            }
            return
        }
        // Saving over a file that didn't load would lose it, so it moves aside first.
        let aside = JSONFile.moveAside(url)
        Log.line("\(problem). The old file is at \(aside.path)")
    }

    // Many changes land in one run loop turn (a load, a title, a favicon), so they share one write.
    func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            scheduled = false
            save()
        }
    }

    func save() {
        collect()
        write()
    }

    func keepFavorites(_ ids: [String]) {
        file.favorites = ids.isEmpty ? nil : ids
    }

    // The encode and the disk write run on one queue, so writes land in the order they were asked for and the main thread pays for neither.
    func write(kept note: String? = nil) {
        let snapshot = file
        let url = url
        writer.async {
            do {
                try TabStore.save(snapshot, to: url)
                if let note { Log.line(note) }
            } catch {
                Log.line("FAIL tabs.json write failed: \(error)")
            }
        }
    }

    // The process exits right after the engine returns, so a queued write would be lost without this.
    func flush() { writer.sync {} }
}
