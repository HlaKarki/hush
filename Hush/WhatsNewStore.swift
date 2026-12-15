import Foundation
import HushCore

@MainActor
final class WhatsNewStore {
    private let file: URL
    private(set) var lines: [ChangelogLine] = []
    private(set) var current: WhatsNew.Result?

    init(file: URL) { self.file = file }

    func load() {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let markdown = try? String(contentsOf: url, encoding: .utf8) else {
            return Log.line("FAIL changelog: not in the bundle")
        }
        lines = Changelog.parse(markdown)
        guard let seen = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode([String].self, from: $0) }) else {
            return write(Set(lines.map(\.text)))
        }
        let result = WhatsNew.unseen(lines, seen: Set(seen))
        current = result.headlines.isEmpty ? nil : result
    }

    func markAllSeen() {
        write(Set(lines.map(\.text)))
        current = nil
    }

    private func write(_ seen: Set<String>) {
        do {
            let data = try JSONEncoder().encode(seen.sorted())
            try data.write(to: file, options: .atomic)
        } catch {
            Log.line("FAIL changelog: couldn't write \(file.lastPathComponent): \(error.localizedDescription)")
        }
    }
}
