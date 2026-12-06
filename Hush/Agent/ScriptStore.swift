import Foundation
import HushCore

// The saved scripts folder: one <id>.json per script and an <id> folder with the shot of each step.
@MainActor
final class ScriptStore {
    private let folder: URL
    private let dates = ISO8601DateFormatter()
    // Only Hush writes the folder, so it is read once and then kept in step with each save and removal.
    private var saved: [ScriptEntry]?

    init(folder: URL) {
        self.folder = folder
    }

    func url(_ id: String) -> URL { folder.appending(path: "\(id).json") }

    func shots(_ id: String) -> URL { folder.appending(path: id, directoryHint: .isDirectory) }

    func freshShots(_ id: String) -> URL { folder.appending(path: "\(id).new", directoryHint: .isDirectory) }

    func exists(_ id: String) -> Bool { FileManager.default.fileExists(atPath: url(id).path) }

    func read(_ id: String) -> JSON? {
        guard let data = try? Data(contentsOf: url(id)) else { return nil }
        return try? JSONDecoder().decode(JSON.self, from: data)
    }

    func steps(_ id: String) -> [JSON]? { read(id)?["steps"]?.array }

    var entries: [ScriptEntry] {
        if let saved { return saved }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let loaded = files.filter { $0.pathExtension == "json" }.compactMap { file -> ScriptEntry? in
            let id = file.deletingPathExtension().lastPathComponent
            guard let script = read(id), let title = script["title"]?.string, let space = script["space"]?.string,
                  let created = script["created"]?.string.flatMap(dates.date(from:)) else {
                Log.line("script \(id) doesn't read as a script, so the command bar leaves it out")
                return nil
            }
            return ScriptEntry(id: id, title: title, space: space, created: created, handoff: script["handoff"]?.bool ?? true,
                               every: script["every"]?.string.flatMap(ScriptRepeat.init(rawValue:)),
                               ran: script["ran"]?.string.flatMap(dates.date(from:)),
                               at: script["at"]?.number.flatMap { Int(exactly: $0) })
        }
        saved = loaded
        return loaded
    }

    func entry(_ id: String) -> ScriptEntry? { entries.first { $0.id == id } }

    // The bar shows the scripts that share a title as one row, so removing it removes them all. Returns their ids.
    func remove(_ id: String) -> [String] {
        let title = entry(id)?.title
        let ids = title.map { title in entries.filter { $0.title == title }.map(\.id) } ?? [id]
        for id in ids {
            for file in [url(id), shots(id)] {
                do {
                    try FileManager.default.removeItem(at: file)
                } catch CocoaError.fileNoSuchFile {
                } catch {
                    Log.line("script \(id) couldn't be removed: \(error)")
                }
            }
        }
        saved?.removeAll { ids.contains($0.id) }
        return ids
    }

    func save(_ entry: ScriptEntry, steps: [JSON]) throws {
        try write(entry, steps: steps)
        saved?.removeAll { $0.id == entry.id }
        saved?.append(entry)
    }

    // A menu switch sits on a chat, so it changes the one script that chat holds and keeps its steps as they are.
    func rewrite(_ id: String, _ change: (inout ScriptEntry) -> Void) throws {
        guard var entry = entry(id) else { return }
        let steps = try JSONDecoder().decode(JSON.self, from: Data(contentsOf: url(id)))["steps"]?.array ?? []
        change(&entry)
        try write(entry, steps: steps)
        saved = saved?.map { $0.id == id ? entry : $0 }
    }

    // The kept entry moves even when the file won't take it, so the clock doesn't start the script again at once.
    func markRan(_ id: String, at time: Date) {
        do {
            try rewrite(id) { $0.ran = time }
        } catch {
            Log.line("script \(id) couldn't keep when it ran: \(error)")
            saved = saved?.map { entry in
                var entry = entry
                if entry.id == id { entry.ran = time }
                return entry
            }
        }
    }

    func installShots(_ id: String) throws {
        try? FileManager.default.removeItem(at: shots(id))
        try FileManager.default.moveItem(at: freshShots(id), to: shots(id))
    }

    private func write(_ entry: ScriptEntry, steps: [JSON]) throws {
        var script: [String: JSON] = ["id": JSON(entry.id), "title": JSON(entry.title), "space": JSON(entry.space),
                                      "created": JSON(dates.string(from: entry.created)), "handoff": JSON(entry.handoff),
                                      "steps": .array(steps)]
        script["every"] = entry.every.map { JSON($0.rawValue) }
        script["ran"] = entry.ran.map { JSON(dates.string(from: $0)) }
        script["at"] = entry.at.map { JSON($0) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(JSON.object(script)).write(to: url(entry.id), options: .atomic)
    }
}
