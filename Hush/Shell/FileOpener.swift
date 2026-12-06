import AppKit

// A test instance only records what it would open, so a scenario never puts an app or Finder window on the user's screen.
@MainActor
final class FileOpener: NSObject, NSDraggingSource {
    struct Opened {
        let path: String
        let how: String
    }

    private(set) var opened: [Opened] = []
    private let testing: Bool

    init(testing: Bool) {
        self.testing = testing
    }

    func open(_ path: String) {
        opened.append(Opened(path: path, how: "open"))
        guard !testing else { return }
        NSWorkspace.shared.open(URL(filePath: path))
    }

    func reveal(_ path: String) {
        opened.append(Opened(path: path, how: "reveal"))
        guard !testing else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }

    // A drag session follows the real mouse, so a test instance only records the drag.
    func drag(_ path: String, from view: NSView, event: NSEvent) {
        opened.append(Opened(path: path, how: "drag"))
        guard !testing else { return }
        guard FileManager.default.fileExists(atPath: path) else { return Log.line("a dragged download is gone: \(path)") }
        let item = NSDraggingItem(pasteboardWriter: URL(filePath: path) as NSURL)
        let point = view.convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32),
                              contents: NSWorkspace.shared.icon(forFile: path))
        view.beginDraggingSession(with: [item], event: event, source: self)
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
