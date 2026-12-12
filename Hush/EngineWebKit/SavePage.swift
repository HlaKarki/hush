import AppKit
import HushCore
import UniformTypeIdentifiers
import WebKit

// WebKit has no save page of its own, so Save Page As writes the page and its frames as one Web Archive, which Safari saves too.
extension HushPage {
    private static var saves = 0

    func savePage() {
        guard let web, let window = web.window else { return Log.line("save page refused, since the page shows in no window") }
        // A PDF, an image or a text file shows in a document of its own type, and an archive of it holds no file, so it saves as that file, as in Chromium.
        // A script would wait on a busy page's process, so the type comes from the page's main response.
        let file = shownFile.flatMap { ["text/html", "application/xhtml+xml"].contains($0.mime) ? nil : UTType(mimeType: $0.mime) }
        let own = file != nil && WebKitSPI.mainResourceData.present
        let saved = own ? file! : .webArchive
        let panel = NSSavePanel()
        let named = own ? shownFile.map { SavedPageName.file(url: url, mime: $0.mime) } : nil
        panel.nameFieldStringValue = named ?? SavedPageName.name(title: title, url: url, type: saved.preferredFilenameExtension ?? "webarchive")
        // The panel puts its type's extension after a name that ends in another type's, so a text file at x.txt.pdf takes any type.
        let kept = named.flatMap { UTType(filenameExtension: ($0 as NSString).pathExtension) }
        panel.allowedContentTypes = named == nil || kept?.conforms(to: saved) == true ? [saved] : []
        panel.directoryURL = profile.downloadsFolder
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let target = panel.url else { return }
            self?.writeSaved(to: target, file: own)
        }
    }

    private func writeSaved(to target: URL, file: Bool) {
        Self.saves += 1
        let id = "wk-page-\(Self.saves)"
        // The row goes to the profile, so a page closed mid-archive still lists its file.
        let profile = profile
        let list: @MainActor @Sendable (DownloadList.State, Int64) -> Void = { state, size in
            profile.onUserDownload?(HushDownload(id: id, path: target.path, logName: profile.logged(target.lastPathComponent), state: state, received: size, total: size, isPrivate: profile.isPrivate))
        }
        guard let web else {
            Log.line("save page failed, since the page closed before its panel ended")
            return list(.failed, 0)
        }
        list(.running, 0)
        let made: @MainActor @Sendable (Result<Data, Error>) -> Void = { result in
            switch result {
            case .failure(let error):
                Log.line("save page failed: \((error as NSError).domain) \((error as NSError).code)")
                list(.failed, 0)
            case .success(let data):
                Task {
                    if let error = await Self.write(data, to: target) {
                        Log.line("save page couldn't write its file: \((error as NSError).domain) \((error as NSError).code)")
                        return list(.failed, 0)
                    }
                    list(.done, Int64(data.count))
                }
            }
        }
        guard file else { return web.createWebArchiveData(completionHandler: made) }
        Self.mainResource(of: web, made)
    }

    // The caller checks that WebKit has the call first, since it is private.
    static func mainResource(of web: WKWebView, _ done: @escaping @MainActor @Sendable (Result<Data, Error>) -> Void) {
        typealias Call = @convention(c) (NSObject, Selector, @escaping @convention(block) (NSData?, NSError?) -> Void) -> Void
        let spi = WebKitSPI.mainResourceData
        spi.imp(web, as: Call.self)?(web, spi.selector) { data, error in
            MainActor.assumeIsolated { done(data.map { .success($0 as Data) } ?? .failure(error ?? CocoaError(.fileReadUnknown))) }
        }
    }

    nonisolated private static func write(_ data: Data, to target: URL) async -> Error? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try data.write(to: target, options: .atomic)
                    done.resume(returning: nil)
                } catch {
                    done.resume(returning: error)
                }
            }
        }
    }
}
