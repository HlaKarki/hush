import AppKit
import HushCore
import WebKit

extension HushProfile {
    @MainActor final class Download {
        let id: String
        let item: WKDownload
        weak var page: HushPage?
        // An agent page's file goes to its task's folder, while the user's own, saved in a handoff too, lands in Downloads and the shell hears.
        let folder: URL?
        var path: String?
        var state: DownloadList.State = .running
        var reported: Set<PageDownload.State> = []
        var watch: NSKeyValueObservation?
        var reportSoon = false
        var blocked = false
        // Where WebKit writes the user's file until it ends, in a folder of its own under the partials.
        var staged: URL?

        init(id: String, item: WKDownload, page: HushPage, mainFrame: Bool) {
            self.id = id
            self.item = item
            self.page = page
            folder = page.savedForUserAtStart[mainFrame] ?? (page.savesForUser?() == true) ? nil : page.downloadsFolder
        }

        var url: String { item.originalRequest?.url?.absoluteString ?? "" }
    }


    private func entry(_ item: WKDownload) -> Download? { downloads.values.first { $0.item === item } }

    func track(_ item: WKDownload, from page: HushPage, mainFrame: Bool) {
        downloadCount += 1
        let entry = Download(id: "wk-\(downloadCount)", item: item, page: page, mainFrame: mainFrame)
        downloads[entry.id] = entry
        item.delegate = self
        // WebKit moves the progress off the main queue and for every chunk, so a report waits for the main queue and runs at most every 0.1 s.
        entry.watch = item.progress.observe(\.completedUnitCount) { [weak self, weak entry] _, _ in
            DispatchQueue.main.async {
                guard let self, let entry, entry.state == .running, entry.path != nil, !entry.reportSoon else { return }
                entry.reportSoon = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    entry.reportSoon = false
                    if entry.state == .running { self.report(entry) }
                }
            }
        }
        Log.line("download started from \(logged(page.url?.host() ?? "a page"))")
    }

    func cancel(_ id: String) -> Bool {
        guard let entry = downloads[id], entry.state == .running else { return false }
        entry.item.cancel { [weak self] _ in
            DispatchQueue.main.async { self?.end(entry, .cancelled) }
        }
        return true
    }

    // The profile is about to be dropped, so the closures keep it alive until each cancel lands and its partial file is removed.
    func cancelAll() {
        onUserDownload = nil
        for entry in downloads.values where entry.state == .running {
            entry.item.cancel { _ in
                DispatchQueue.main.async { self.end(entry, .cancelled) }
            }
        }
    }

    private func end(_ entry: Download, _ state: DownloadList.State) {
        guard entry.state == .running else { return }
        entry.state = state
        entry.watch = nil
        // Chromium deletes what a stopped download wrote and WebKit can leave it, so the profile deletes it.
        if let staged = entry.staged {
            try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
        } else if state != .done, let path = entry.path {
            try? FileManager.default.removeItem(atPath: path)
        }
        report(entry)
        Log.line("download \(state.rawValue): \(logged(((entry.path ?? "") as NSString).lastPathComponent))")
        downloads[entry.id] = nil
    }

    private func report(_ entry: Download) {
        guard let path = entry.path else { return }
        let progress = entry.item.progress
        if entry.folder == nil {
            let onDisk = entry.state == .done ? (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber : nil
            let size = onDisk?.int64Value
            onUserDownload?(HushDownload(id: entry.id, path: path, logName: logged((path as NSString).lastPathComponent), state: entry.state,
                                        received: size ?? max(0, progress.completedUnitCount),
                                        total: size ?? max(0, progress.totalUnitCount), blocked: entry.blocked,
                                        isPrivate: isPrivate))
        }
        let state: PageDownload.State = switch entry.state {
        case .running: .started
        case .done: .done
        case .cancelled, .failed: .failed
        }
        guard !entry.reported.contains(state), let page = entry.page else { return }
        entry.reported.insert(state)
        let reason: String? = switch entry.state {
        case .cancelled: "cancelled"
        case .failed: "interrupted"
        case .running, .done: nil
        }
        page.onDownload?(PageDownload(id: entry.id, url: entry.url, path: path, state: state, reason: reason))
    }
}

extension HushProfile: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor (URL?) -> Void) {
        guard let entry = entry(download) else { return completionHandler(nil) }
        let folder = entry.folder ?? downloadsFolder
        let taken = Set(downloads.values.compactMap(\.path))
        let name = suggestedFilename.isEmpty ? "download" : suggestedFilename
        let target = DownloadName.free(name, in: folder, taken: taken) { FileManager.default.fileExists(atPath: $0.path) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            Log.line("FAIL download folder \(folder.path) couldn't be made: \(error.localizedDescription)")
            return completionHandler(nil)
        }
        entry.path = target.path
        guard entry.folder == nil else {
            completionHandler(target)
            return report(entry)
        }
        let holder = partials.appending(path: UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: holder, withIntermediateDirectories: true)
        } catch {
            Log.line("FAIL download partials folder couldn't be made: \(error.localizedDescription)")
            return completionHandler(nil)
        }
        let staged = holder.appending(path: target.lastPathComponent)
        entry.staged = staged
        completionHandler(staged)
        report(entry)
    }

    // The name picked at the start can be taken by the end, so the move picks again, and the user's row follows the file.
    private func land(_ entry: Download) {
        guard let staged = entry.staged, let path = entry.path else { return end(entry, .done) }
        let taken = Set(downloads.values.filter { $0 !== entry }.compactMap(\.path))
        let target = DownloadName.free((path as NSString).lastPathComponent, in: downloadsFolder, taken: taken) {
            FileManager.default.fileExists(atPath: $0.path)
        }
        do {
            try FileManager.default.createDirectory(at: downloadsFolder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: staged, to: target)
        } catch {
            entry.blocked = Self.keptOut(of: downloadsFolder)
            Log.line("download couldn't move into Downloads: \((error as NSError).domain) \((error as NSError).code)\(entry.blocked ? ", since macOS keeps Hush out of the folder" : "")")
            return end(entry, .failed)
        }
        entry.path = target.path
        end(entry, .done)
    }

    // macOS answers EPERM to Hush's own write once the user turned its Downloads switch off, so a test file tells that apart.
    private static func keptOut(of folder: URL) -> Bool {
        let probe = folder.appending(path: ".hush-write-check-\(UUID().uuidString)").path
        let fd = open(probe, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        if fd >= 0 {
            close(fd)
            unlink(probe)
            return false
        }
        return errno == EPERM || errno == EACCES
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let entry = entry(download) else { return }
        land(entry)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let entry = entry(download) else { return }
        let failure = error as NSError
        let cancelled = failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled
        if !cancelled { Log.line("download failed, \(failure.domain) \(failure.code), resume data \(resumeData == nil ? "none" : "kept")") }
        end(entry, cancelled ? .cancelled : .failed)
    }
}
