import AppKit

// A background-only app that owns its checkout's link scheme for S24. It writes each URL it's asked to open next to its
// bundle and quits, and being background-only it never takes focus from the user.
final class Catcher: NSObject, NSApplicationDelegate {
    func application(_ app: NSApplication, open urls: [URL]) {
        let log = Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "opened.txt")
        let lines = Data(urls.map { $0.absoluteString + "\n" }.joined().utf8)
        if let handle = try? FileHandle(forWritingTo: log) {
            handle.seekToEndOfFile()
            handle.write(lines)
            try? handle.close()
        } else {
            try? lines.write(to: log)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { NSApp.terminate(nil) }
    }
}

let catcher = Catcher()
NSApplication.shared.delegate = catcher
NSApp.run()
