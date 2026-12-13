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
    func addFromStore(_ text: String, on page: HushPage, in space: Space?) async -> StoreFailure? {
        guard let space else { return .file(.privateWindow) }
        // Claude can type in a lent tab, so only a tab in the user's own hands starts a download.
        guard !page.lent else { return .lent }
        let id: String
        do throws(StoreFailure) { id = try StoreLink.id(in: text) } catch { return error }
        return await storeFetch.fetch(id) { [weak self, weak page] file in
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
                page.askAboutExtension(found.name, kinds: found.lines, verb: .add, allSpaces: HushPage.offersAllSpaces(page, .add, id)) {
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

extension AppController {
    // The store's own Add button does nothing in WebKit, so the shell offers its own. A lent tab adds no extensions and a store page outside a Space has no profile to add to, so neither gets an offer.
    var storeOffer: StoreOffer? {
        guard let page = main.page, !page.lent, let id = page.url.flatMap({ storeFetch.endpoint?.item(on: $0) }),
              let folder = space(of: page)?.profile, let profile = engine.profiles[folder] else { return nil }
        return StoreOffer(id: id, installed: profile.installedExtensions().contains { $0.id == id }, busy: storeFetch.running)
    }

    func showStoreOffer() { main.shell?.toolbar.showStore(storeOffer?.state) }

    @objc func addStoreExtension(_ sender: Any?) {
        guard let offer = storeOffer, offer.state.acts, let page = main.page else { return }
        Task {
            guard let failure = await addFromStore(offer.id, on: page, in: space(of: page)) else { return }
            toast?.show(failure.said, .problem)
        }
    }
}
