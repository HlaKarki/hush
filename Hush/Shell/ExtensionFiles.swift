import Foundation
import HushCore

extension AppController {
    @discardableResult
    func installExtension(fromFile path: String, in space: Space, fromStore: Bool = false) async -> Result<PackedInstall, PackedFailure> {
        guard let profile = try? await spaces.profile(for: space) else { return .failure(.didntLoad) }
        let result = await profile.installPacked(path, fromStore: fromStore)
        guard case .success(let made) = result, made.outcome != .removed else { return result }
        sharedExtensions.keep(made.id, file: path)
        extensionAdded(made.id, made.name, everywhere: false, in: space.id)
        // A shared extension is one extension to the user, so the Spaces that already hold it take the new version too.
        if made.outcome == .updated, sharedExtensions.shares.isShared(made.id), let kept = sharedExtensions.folder(of: made.id) {
            for (folder, other) in engine.profiles where folder != profile.folder && other.installedExtensions().contains(where: { $0.id == made.id && $0.enabled }) {
                _ = await other.installPacked(kept)
            }
        }
        return result
    }

    // The list page shows a refused file's reason in its own line, and Chromium shows a new extension's icon with no toast, so a plain add toasts nothing.
    func installPicked(_ path: String, in space: Space, fromStore: Bool = false) async -> PackedFailure? {
        switch await installExtension(fromFile: path, in: space, fromStore: fromStore) {
        case .success(let made):
            switch made.outcome {
            case .updated: toast?.show("Updated \(made.name) to \(made.version)", .done)
            case .same: toast?.show("\(made.name) \(made.version) is already installed", .note)
            case .installed, .removed: break
            }
            return nil
        case .failure(let failure):
            return failure
        }
    }

    // Nothing checks the store file's signature, so the user's yes in the prompt comes before anything installs.
    func addFromStore(_ text: String, on page: HushPage, in space: Space?, under: CGRect? = nil,
                      progress: @escaping @MainActor (StoreProgress?) -> Void = { _ in }) async -> StoreFailure? {
        guard let space else { return .file(.privateWindow) }
        // Claude can type in a lent tab, so only a tab in the user's own hands starts a download.
        guard !page.lent else { return .lent }
        let id: String
        do throws(StoreFailure) { id = try StoreLink.id(in: text) } catch { return error }
        return await storeFetch.fetch(id, progress: progress) { [weak self, weak page] file in
            guard let self, let page, let profile = try? await spaces.profile(for: space) else { return .file(.didntLoad) }
            let found: PackedPreview
            switch await profile.previewPacked(file.path) {
            case .success(let preview): found = preview
            case .failure(let failure): return .file(failure)
            }
            guard found.id == id else {
                Log.line("store fetch for \(id) brought \(found.id), so nothing installs")
                return .wrongExtension
            }
            let (yes, everywhere) = await withCheckedContinuation { (done: CheckedContinuation<(Bool, Bool), Never>) in
                let answer = StoreAnswer { done.resume(returning: ($0, $1)) }
                page.askAboutExtension(found.name, kinds: found.lines, verb: .add, allSpaces: HushPage.offersAllSpaces(page, .add, id),
                                       limits: found.limits, under: under) {
                    answer.give($0, $1)
                }
            }
            guard yes else {
                Log.line("store extension not added: \(id)")
                return nil
            }
            guard everywhere else { return await installPicked(file.path, in: space, fromStore: true).map(StoreFailure.file) }
            switch await installExtension(fromFile: file.path, in: space, fromStore: true) {
            case .success(let made) where made.outcome == .removed:
                return nil
            case .success(let made):
                extensionAdded(made.id, made.name, everywhere: true, in: space.id)
                return nil
            case .failure(let failure):
                return .file(failure)
            }
        }
    }
}

final class StoreAnswer {
    private var done: ((Bool, Bool) -> Void)?

    init(_ done: @escaping (Bool, Bool) -> Void) {
        self.done = done
    }

    func give(_ yes: Bool, _ everywhere: Bool) {
        done?(yes, everywhere)
        done = nil
    }

    // A tab that closes drops its ask with no answer, so an ask nobody can answer any more counts as a no.
    deinit {
        done?(false, false)
    }
}

// MARK: Updates

extension AppController {
    func checkForExtensionUpdates() async -> StoreFailure? {
        switch await extensionUpdates.check() {
        case .success(let report):
            toast?.show(report.said, report.kind == .done ? .done : .note)
            return nil
        case .failure(let failure):
            return failure
        }
    }

    func updateExtension(_ id: String, on page: HushPage) async -> StoreFailure? {
        switch await extensionUpdates.update(id, on: page, inProfile: space(of: page)?.profile) {
        case .success(let made):
            if let made { toast?.show("Updated \(made.name) to \(made.version)", .done) }
            return nil
        case .failure(let failure):
            return failure
        }
    }
}

// MARK: Add to Hush

struct StoreAdding {
    let id: String
    weak var page: HushPage?
    var progress: StoreProgress?
    // The ask waits after the download, so the button stops counting then.
    var downloaded = false
}

struct StoreNote {
    let id: String
    let said: String
    weak var page: HushPage?
}

struct StoreLine {
    let id: String
    let state: StoreOffer.State
    let title: String
    let note: String?
}

extension AppController {
    // The store's own Add button does nothing in WebKit, so the shell offers its own. A lent tab adds no extensions and a store page outside a Space has no profile to add to, so neither gets an offer.
    func storeLine(_ id: String, on page: HushPage) -> StoreLine? {
        guard !page.lent else { return nil }
        let state: StoreOffer.State
        if page.profile.isPrivate {
            state = .privateWindow
        } else {
            guard let folder = space(of: page)?.profile, let profile = engine.profiles[folder] else { return nil }
            state = StoreOffer(id: id, installed: profile.installedExtensions().contains { $0.id == id }, busy: storeFetch.running).state
        }
        let counting = state == .busy && storeAdding?.id == id && storeAdding?.downloaded == false
        let title = counting ? storeAdding?.progress?.title ?? "Adding" : state.title
        return StoreLine(id: id, state: state, title: title, note: state == .add && storeFailure?.id == id && storeFailure?.page === page ? storeFailure?.said : nil)
    }

    func storeLine(on page: HushPage?) -> StoreLine? {
        guard let page, let id = page.url.flatMap({ storeFetch.endpoint?.item(on: $0) }) else { return nil }
        return storeLine(id, on: page)
    }

    var storeOffer: StoreLine? { storeLine(on: main.page) }

    // The toolbar names the item in the address at once, and the page's own button follows the item in its view.
    func showStoreOffer() {
        var shown = [main!]
        for window in windows where window !== main { shown.append(window) }
        for window in shown { window.shell?.toolbar.showStore(storeLine(on: window.page)) }
        var pages = shown.compactMap { $0.page }
        if let adding = storeAdding?.page, !pages.contains(where: { $0 === adding }) { pages.append(adding) }
        for page in pages {
            guard let url = page.url, HushPage.storePage(url) else { continue }
            let id = page === storeAdding?.page ? storeAdding?.id : storeFetch.endpoint?.item(on: url)
            guard let id, let line = storeLine(id, on: page) else { continue }
            page.showStore(id, StoreView(title: line.title, acts: line.state.acts, note: line.note))
        }
    }

    @objc func addStoreExtension(_ sender: Any?) {
        guard let offer = storeOffer, offer.state.acts, let page = main.page else { return }
        addFromStorePage(offer.id, on: page, under: nil)
    }

    func addFromStorePage(_ id: String, on page: HushPage, under: CGRect?) {
        guard storeLine(id, on: page)?.state.acts == true else { return }
        let space = space(of: page)
        let profile = space?.profile.flatMap { engine.profiles[$0] }
        let had = profile?.installedExtensions().contains { $0.id == id } == true
        if storeFailure?.page === page { storeFailure = nil }
        storeAdding = StoreAdding(id: id, page: page)
        Task {
            let failure = await addFromStore(id, on: page, in: space, under: under) { [weak self] step in
                guard let self, storeAdding?.id == id, storeAdding?.downloaded == false else { return }
                storeAdding?.progress = step
                storeAdding?.downloaded = step == nil
                showStoreOffer()
            }
            storeAdding = nil
            if let failure {
                storeFailure = StoreNote(id: id, said: failure.said, page: page)
                toast?.show("\(failure.said). Nothing was added.", .problem, action: "Try Again", seconds: 10) { [weak self, weak page] in
                    guard let self, let page else { return }
                    addFromStorePage(id, on: page, under: under)
                }
            } else if !had, let profile, let made = profile.installedExtensions().first(where: { $0.id == id }) {
                profile.pinExtension(id, true)
                (windows.first { $0.page === page } ?? windows.first { $0.shownBrowser?.pages.contains { $0 === page } == true } ?? main).noteExtension(id, made.name)
            }
            showStoreOffer()
        }
    }
}
