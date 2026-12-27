import Foundation
import HushCore

// The history's two files. One thread opens them before the profile exists and only the writes queue touches them after, so nothing here needs a lock.
final class HistoryFiles: @unchecked Sendable {
    struct Saved: Codable {
        var history: [VisitedPage]
        var searches: [[String]]
        var zooms: [String: Double]?
    }

    // What a launch reads. With no files the disk holds pages Hush couldn't read, so nothing may be written over them.
    struct Opened: Sendable {
        var files: HistoryFiles?
        var pages: [VisitedPage] = []
        var rows: [String: Int] = [:]
        var searches: [SearchSite] = []
        var zooms: [String: Double] = [:]
        // The base already holds every page, since the log had no changes.
        var compacted = true
        // The log holds lines that don't read or is past what a compaction is worth, so the next save writes a new base and drops it.
        var rewrite = false
    }

    private static let baseName = "profile.json"
    private static let logName = "history.jsonl"
    private let base: URL
    private let log: URL
    let name: String
    private var baseBytes = 0
    private(set) var logBytes = 0
    private var asked = false
    // The bytes of appends that failed. The next append writes them first, so no page is lost while Hush runs.
    private var owed = Data()
    // Where the last whole line ends, set once a failed write or a kill can have left half a line after it.
    private var goodEnd: UInt64?

    var owes: Bool { !owed.isEmpty }
    // The last compaction wrote its base and dropped its log. A delete asks this, since a file that stays still holds the pages it took.
    private(set) var folded = true

    init(dir: URL, name: String) {
        base = dir.appending(path: Self.baseName)
        log = dir.appending(path: Self.logName)
        self.name = name
    }

    // Decoding 67,376 pages takes over 100 ms, so a launch reads them off the main thread. This makes no folder, since its Space can be deleted meanwhile.
    static func open(dir: URL, name: String, hold: TimeInterval = 0) -> Opened {
        let start = Date()
        var opened = read(dir: dir, name: name)
        opened.rows = HistoryLog.index(opened.pages)
        let ms = String(format: "%.1f", Date().timeIntervalSince(start) * 1000)
        // The bench reads the time and the thread from this line, so keep its words.
        Log.line("history of \(name): read \(opened.pages.count) pages in \(ms) ms, \(Thread.isMainThread ? "on" : "off") the main thread")
        if hold > 0 {
            Log.line("history of \(name) holds its load up to \(hold) s before the profile")
            _ = holdEnd.wait(timeout: .now() + hold)
        }
        return opened
    }

    // The hold blocks the reading thread, so a read back on the main thread freezes the window a test watches.
    private static let holdEnd = DispatchSemaphore(value: 0)
    static func endHold() { holdEnd.signal() }

    // A torn last line is the one append a kill cut short, so it goes. A bad line before it is skipped, since each line stands alone.
    private static func read(dir: URL, name: String) -> Opened {
        let files = HistoryFiles(dir: dir, name: name)
        var opened = Opened(files: files)
        do {
            if let data = try read(files.base) {
                if let saved = try? JSONDecoder().decode(Saved.self, from: data) {
                    opened.pages = saved.history
                    opened.searches = saved.searches.compactMap { $0.count == 3 ? SearchSite(name: $0[0], keyword: $0[1], template: $0[2]) : nil }
                    opened.zooms = saved.zooms ?? [:]
                    files.baseBytes = data.count
                } else {
                    // The log is only changes to this base, so both move and no save writes over them.
                    try files.moveAside()
                    Log.line("history of \(name): profile.json doesn't read, so it and history.jsonl moved aside as .broken files and the history starts empty")
                    return opened
                }
            }
        } catch {
            opened.files = nil
            Log.line("FAIL history of \(name): profile.json can't be opened or moved (\(code(error))), so it stays and this launch saves no history")
        }
        let replay = Date()
        let data: Data
        do {
            guard let found = try read(files.log) else { return opened }
            data = found
        } catch {
            opened.files = nil
            Log.line("FAIL history of \(name): history.jsonl can't be opened (\(code(error))), so it stays and this launch saves no history")
            return opened
        }
        let read = HistoryLog.read(data)
        if opened.files != nil {
            if !read.skipped.isEmpty {
                do {
                    let copy = try files.copyLogAside()
                    opened.rewrite = true
                    Log.line("history of \(name): lines of history.jsonl that don't read: \(read.skipped.count) skipped, \(read.changes.count) kept, and a copy of the file is at \(copy)")
                } catch {
                    Log.line("FAIL history of \(name): history.jsonl has \(read.skipped.count) lines that don't read and no copy of it could be made (\(code(error)))")
                }
            }
            files.logBytes = read.keep
            if read.torn {
                files.goodEnd = UInt64(read.keep)
                opened.rewrite = files.append(Data()) || opened.rewrite
                Log.line("history of \(name): dropped a torn last line of history.jsonl")
            } else if read.unterminated {
                // The last record landed whole without its newline, so it stays and the next append starts on a line of its own.
                opened.rewrite = files.append(Data("\n".utf8)) || opened.rewrite
            }
        }
        HistoryLog.apply(read.changes, to: &opened.pages)
        opened.compacted = read.changes.isEmpty
        let ms = String(format: "%.1f", Date().timeIntervalSince(replay) * 1000)
        Log.line("history of \(name): replayed \(read.changes.count) changes from a \(data.count / 1024) KB log in \(ms) ms")
        return opened
    }

    // Only a missing file reads as none. Any other error means pages that are there and can't be seen.
    private static func read(_ file: URL) throws -> Data? {
        do { return try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private static func code(_ error: Error) -> String { "\((error as NSError).domain) \((error as NSError).code)" }

    // Answers true once the log passes what a compaction is worth, and only once until that compaction runs.
    func append(_ data: Data) -> Bool {
        guard !data.isEmpty || owes || goodEnd != nil else { return false }
        let bytes = owed + data
        var start: UInt64?
        do {
            if !FileManager.default.fileExists(atPath: log.path) { try Data().write(to: log) }
            let handle = try FileHandle(forWritingTo: log)
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            let from = min(end, goodEnd ?? end)
            start = from
            if from < end { try handle.truncate(atOffset: from) }
            try handle.write(contentsOf: bytes)
            logBytes += bytes.count
            owed = Data()
            goodEnd = nil
        } catch {
            owed = bytes
            if let start { goodEnd = start }
            Log.line("FAIL history log write failed for \(name): \(error.localizedDescription)")
            return false
        }
        guard !asked, HistoryLog.compacts(log: logBytes, base: baseBytes) else { return false }
        asked = true
        return true
    }

    // A base that didn't land keeps the log, so the next launch still reads every change.
    func compact(pages: Int, hold: TimeInterval, encode: () throws -> Data) {
        let start = Date()
        folded = false
        do {
            let data = try encode()
            try data.write(to: base, options: .atomic)
            baseBytes = data.count
        } catch {
            return Log.line("FAIL history base write failed for \(name): \(error.localizedDescription)")
        }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        if hold > 0 {
            Log.line("history of \(name) holds its compaction \(hold) s between the rename and the empty")
            Thread.sleep(forTimeInterval: hold)
        }
        do {
            do { try FileManager.default.removeItem(at: log) } catch CocoaError.fileNoSuchFile {}
            // A log that stays replays over the new base, so what it still lacks is owed until it goes.
            owed = Data()
            goodEnd = nil
            folded = true
        } catch {
            Log.line("FAIL history log removal failed for \(name): \(error.localizedDescription)")
        }
        Log.line("history of \(name) compacted: \(pages) pages and a \(logBytes / 1024) KB log into a \(baseBytes / 1024) KB base in \(ms) ms")
        logBytes = 0
        asked = false
    }

    private func moveAside() throws {
        let aside = try asideNames()
        for (file, name) in [(base, aside.base), (log, aside.log)] {
            do { try FileManager.default.moveItem(at: file, to: sibling(name)) } catch CocoaError.fileNoSuchFile {}
        }
    }

    private func copyLogAside() throws -> String {
        let name = try asideNames().log
        try FileManager.default.copyItem(at: log, to: sibling(name))
        return name
    }

    private func asideNames() throws -> HistoryAside {
        HistoryAside.free(in: Set(try FileManager.default.contentsOfDirectory(atPath: base.deletingLastPathComponent().path)))
    }

    private func sibling(_ name: String) -> URL { base.deletingLastPathComponent().appending(path: name) }

    // The copies hold old addresses and nothing reads them back, so a history delete takes them too.
    static func removeAside(in dir: URL, name: String, withHistory: Bool) -> Bool {
        do {
            let own = withHistory ? [baseName, logName] : []
            for file in try FileManager.default.contentsOfDirectory(atPath: dir.path) where own.contains(file) || HistoryAside.holds(file) {
                try FileManager.default.removeItem(at: dir.appending(path: file))
            }
            return true
        } catch {
            Log.line("FAIL history of \(name): a history file stayed after a history delete (\(code(error)))")
            return false
        }
    }
}
