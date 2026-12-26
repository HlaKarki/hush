import Foundation

enum Log {
    // A probe's line before launch once sent a test instance's whole log into the user's, so the path comes from the arguments.
    static let fileURL: URL = {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--hush-test"), args.indices.contains(i + 1) {
            return URL(fileURLWithPath: args[i + 1]).appending(path: "hush.log")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/\(HushEngine.home)/hush.log")
    }()

    nonisolated(unsafe) private static var handle: FileHandle? = {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Two launches can share one log, so each write appends instead of landing at a stale offset over the other's lines.
        let fd = open(fileURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        return fd < 0 ? nil : FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }()

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    // A slow disk has held one write for over a second, so the lines go out from their own queue and no caller waits.
    private static let queue = DispatchQueue(label: "dev.hla.hush.log", qos: .userInitiated)

    static func line(_ text: String) {
        let at = Date()
        queue.async {
            let data = Data("\(stamp.string(from: at)) \(text)\n".utf8)
            FileHandle.standardError.write(data)
            handle?.write(data)
        }
        Tracer.note(.log(text))
    }

    // An exit drops the lines still in the queue, so call this before one.
    static func finish() { queue.sync {} }

    static func written() async {
        await withCheckedContinuation { done in queue.async { done.resume() } }
    }
}
