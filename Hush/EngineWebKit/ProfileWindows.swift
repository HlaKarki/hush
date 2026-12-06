import Foundation
import HushCore

extension HushProfile {
    private struct ClosedWindows: Codable {
        struct Window: Codable {
            let id: Int
            let pages: [PageState]
        }
        var next = 1
        var windows: [Window] = []
    }

    private var closedFile: URL? { dir?.appending(path: "closed-windows.json") }

    private func readClosed() -> ClosedWindows {
        guard let file = closedFile, let data = try? Data(contentsOf: file) else { return ClosedWindows() }
        return (try? JSONDecoder().decode(ClosedWindows.self, from: data)) ?? ClosedWindows()
    }

    private func writeClosed(_ closed: ClosedWindows) -> Bool {
        guard let file = closedFile, let data = try? JSONEncoder().encode(closed) else { return false }
        do {
            try data.write(to: file, options: .atomic)
            return true
        } catch {
            Log.line("FAIL closed windows write failed for \(name): \(error.localizedDescription)")
            return false
        }
    }

    // WebKit keeps no closed windows, so the profile keeps the newest 25 the way Chromium's tab restore list does, and a restore uses one up.
    func keepWindow(_ pages: [PageState]) -> Int? {
        var closed = readClosed()
        let id = closed.next
        closed.next += 1
        closed.windows.append(.init(id: id, pages: pages))
        closed.windows = Array(closed.windows.suffix(25))
        return writeClosed(closed) ? id : nil
    }

    func takeWindow(_ id: Int) -> [PageState]? {
        var closed = readClosed()
        guard let index = closed.windows.firstIndex(where: { $0.id == id }) else { return nil }
        let pages = closed.windows.remove(at: index).pages
        _ = writeClosed(closed)
        return pages
    }
}
