import AppKit

// A file input on one of the user's own tabs, asked through the Mac's open panel as a sheet on the page's window.
@MainActor
final class FileChooser {
    private let panel = NSOpenPanel()
    private weak var window: NSWindow?
    private var done: (([URL]?) -> Void)?

    init(many: Bool, folders: Bool, on window: NSWindow, done: @escaping ([URL]?) -> Void) {
        self.window = window
        self.done = done
        panel.allowsMultipleSelection = many
        panel.canChooseDirectories = folders
        panel.canChooseFiles = !folders
        // The sheet keeps this chooser until it ends, so a page that lets go of it early still gets its one answer.
        panel.beginSheetModal(for: window) { response in
            self.answer(response == .OK ? self.panel.urls : nil)
        }
    }

    // WebKit raises on a second answer and on none, so whichever of the sheet and the page's leaving comes first answers alone.
    private func answer(_ urls: [URL]?) {
        guard let done else { return }
        self.done = nil
        Log.line("file chooser \(urls.map { "answered with \($0.count) picked" } ?? "cancelled")")
        done(urls)
    }

    func drop() {
        guard done != nil else { return }
        Log.line("file chooser dropped, since its page left")
        answer(nil)
        if panel.sheetParent != nil { window?.endSheet(panel, returnCode: .cancel) }
    }
}

extension HushPage {
    func chooseFiles(many: Bool, folders: Bool, done: @escaping ([URL]?) -> Void) {
        fileChooser?.drop()
        // A sheet on a task's hidden window would wait forever, and only that window can't become key.
        guard let window = web?.window, window.canBecomeKey else {
            Log.line("file chooser refused, since its page is in no window the user sees")
            return done(nil)
        }
        fileChooser = FileChooser(many: many, folders: folders, on: window) { [weak self] urls in
            self?.fileChooser = nil
            done(urls)
        }
    }
}
