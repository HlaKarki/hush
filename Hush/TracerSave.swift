import AppKit
import HushCore
import os

extension Tracer {
    static let folder = Log.fileURL.deletingLastPathComponent().appending(path: "hiccups", directoryHint: .isDirectory)
    private static let saves = OSAllocatedUnfairLock(initialState: HiccupSaves())

    static var reports: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
    }

    static func saveIfDue(ms: Double, reason: String) {
        guard saves.withLock({ $0.due(ms: ms, at: now) }) else { return }
        save(reason: reason)
    }

    static func forgetSaves() {
        saves.withLock { $0 = HiccupSaves() }
    }

    static func save(reason: String, then: (@MainActor (URL?) -> Void)? = nil) {
        let snapshot = snapshot(reason: reason)
        naming.async {
            let file = write(snapshot).file
            guard let then else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { then(file) } }
        }
    }

    @discardableResult
    static func saveNow(reason: String) -> URL? {
        write(snapshot(reason: reason)).file
    }

    @MainActor
    static func saved(reason: String, window: Double = TraceLimits.window) async -> (report: JSON, file: URL?) {
        let snapshot = snapshot(reason: reason, window: window)
        return await withCheckedContinuation { done in naming.async { done.resume(returning: write(snapshot)) } }
    }

    private static func write(_ snapshot: Snapshot) -> (report: JSON, file: URL?) {
        let report = build(snapshot)
        let name = HiccupReport.fileName(saved: snapshot.saved, reason: snapshot.reason)
        let file = folder.appending(path: name)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try encoder.encode(report).write(to: file, options: .atomic)
        } catch {
            Log.line("hiccup report not saved: \(error.localizedDescription)")
            return (report, nil)
        }
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []).map {
            (name: $0.lastPathComponent, saved: (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
        }
        for stale in HiccupReport.stale(files, new: name) { try? FileManager.default.removeItem(at: folder.appending(path: stale)) }
        let first = report["summary"]?.array?.first?.string ?? ""
        Log.line("hiccup report saved: \(name), \(first.range(of: ". ").map { String(first[..<$0.lowerBound]) + "." } ?? first)")
        return (report, file)
    }

    // A stall can end before NSApp exists, so this reads it as an optional.
    @MainActor
    static func shown() -> (pages: Int, live: Int, hz: Double?)? {
        guard let app = NSApp as NSApplication?, let engine = (app.delegate as? AppController)?.engine else { return nil }
        let screen = app.windows.first(where: \.isVisible)?.screen ?? NSScreen.main
        return (engine.pages.count, engine.pages.filter { !$0.asleep }.count, screen.map { Double($0.maximumFramesPerSecond) })
    }
}
