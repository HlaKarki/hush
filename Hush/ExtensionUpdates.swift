import Foundation
import HushCore

// extension-updates.json keeps the last check's time and the updates that wait for the user, so a relaunch asks the store no sooner than a day after.
@MainActor
final class ExtensionUpdates {
    private struct Offered {
        var updated: PackedInstall?
        var failure: StoreFailure?
    }

    private let file: URL
    private let fetch: StoreFetch
    private let engine: HushEngine
    private let shared: SharedExtensions
    private(set) var state = UpdateState()
    private var timer: DispatchWorkItem?
    private var running: Task<Result<UpdateReport, StoreFailure>, Never>?
    private var started = false
    // Every Space's profile folder, loaded or not.
    var folders: (() -> [String])?

    init(file: URL, fetch: StoreFetch, engine: HushEngine, shared: SharedExtensions) {
        self.file = file
        self.fetch = fetch
        self.engine = engine
        self.shared = shared
        guard let data = try? Data(contentsOf: file) else { return }
        do {
            state = try UpdateState.read(data)
        } catch {
            JSONFile.moveAside(file)
            Log.line("extension-updates.json unreadable, so it moved aside")
        }
    }

    private var on: Bool { fetch.endpoint != nil }

    private func change(_ edit: (inout UpdateState) -> Void) {
        var next = state
        edit(&next)
        guard next != state else { return }
        state = next
        do { try state.written().write(to: file, options: .atomic) } catch {
            Log.line("FAIL extension-updates.json write failed: \((error as NSError).code)")
        }
    }

    // An off extension takes no update until it is on, so only the questions about where a copy came from count its copy too.
    private func copies(includingOff: Bool = false) -> [StoreCopy] {
        Set(folders?() ?? []).sorted().flatMap { engine.packedCopies(inProfile: $0, includingOff: includingOff) }
    }

    func fromStore(_ id: String) -> Bool { copies(includingOff: true).contains { $0.id == id && $0.fromStore } }

    // A profile's settle can take an extension out, so the catch up runs after it and never puts a new version of that one in.
    func settled(_ profile: HushProfile) {
        guard on else { return }
        // A launch's first paint shares the main thread with no check, so the first one waits 2 s past the first settle.
        if !started {
            started = true
            schedule(after: 2)
        }
        Task { await catchUp(profile) }
    }

    private func schedule(after least: TimeInterval) {
        timer?.cancel()
        guard on else { return }
        let work = DispatchWorkItem { [weak self] in Task { _ = await self?.check() } }
        timer = work
        let wait = max(least, UpdatePlan.nextCheck(state, now: Date()).timeIntervalSinceNow)
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + wait, execute: work)
    }

    // The user's button and the timer can ask at once, so the second one takes the first one's answer.
    func check() async -> Result<UpdateReport, StoreFailure> {
        if let running { return await running.value }
        let task = Task { await checkNow() }
        running = task
        let result = await task.value
        running = nil
        schedule(after: 60)
        return result
    }

    private func checkNow() async -> Result<UpdateReport, StoreFailure> {
        guard fetch.endpoint != nil else { return .failure(.testing) }
        let asks = UpdatePlan.asks(copies())
        let held = Set(copies(includingOff: true).map(\.id))
        guard !asks.isEmpty else {
            change {
                $0 = $0.only(held)
                $0.checked = Date()
                $0.failures = 0
            }
            return .success(UpdateReport())
        }
        let answers: [String: UpdateAnswer]
        switch await fetch.updates(asks) {
        case .success(let found):
            answers = found
            change {
                $0 = $0.only(held)
                $0.checked = Date()
                $0.failures = 0
            }
        case .failure(let failure):
            change {
                $0.checked = Date()
                $0.failures += 1
            }
            return .failure(failure)
        }
        var report = UpdateReport()
        for ask in asks {
            switch answers[ask.id] {
            case .newer(let version):
                // A version that waits for the user was downloaded once already, so later checks leave it at the store.
                if state.waiting[ask.id] == version || state.declined[ask.id] == version { continue }
                Log.line("extension update found: \(ask.id) \(ask.version) to \(version)")
                // A Space that hasn't opened keeps the old version asked, so the file Hush already kept serves it with no second download.
                let kept = state.kept[ask.id] == version ? shared.kept(ask.id) : nil
                let offered = if let kept { await offer(kept, of: ask.id) } else { await take(ask.id) }
                if let made = offered.updated { report.updated.append(.init(name: made.name, version: made.version)) }
            case .unknown(let code):
                Log.line("extension update check: \(ask.id) answered \(code)")
            case .current, nil:
                break
            }
        }
        report.waiting = behind()
        return .success(report)
    }

    // The user chose to stay below the waiting version, so a check leaves it alone until a newer one arrives.
    func keepVersion(_ id: String) {
        change {
            if let version = $0.waiting[id] { $0.declined[id] = version }
            $0.waiting[id] = nil
            $0.added[id] = nil
        }
    }

    private func behind() -> Int {
        let loaded = engine.profiles.keys.flatMap { engine.packedCopies(inProfile: $0) }
        return state.waiting.filter { id, version in loaded.contains { $0.id == id && ChromeVersion.newer(version, than: $0.version) } }.count
    }

    private func take(_ id: String) async -> Offered {
        var offered = Offered()
        let failure = await fetch.fetch(id) { [weak self] file in
            guard let self else { return nil }
            offered = await offer(file.path, of: id)
            return nil
        }
        if let failure { offered.failure = failure }
        return offered
    }

    // Each profile decides by what its own copy was allowed, so two Spaces on two versions can get two answers.
    private func offer(_ path: String, of id: String) async -> Offered {
        var offered = Offered()
        var waits = false
        for folder in engine.profiles.keys.sorted() {
            guard let profile = engine.profiles[folder] else { continue }
            await profile.extensionsLoaded()
            guard let copy = engine.packedCopies(inProfile: folder).first(where: { $0.id == id }) else { continue }
            let found: PackedPreview
            switch await profile.previewPacked(path) {
            case .success(let preview):
                found = preview
            case .failure(let failure):
                offered.failure = .file(failure)
                continue
            }
            // The user can remove the extension while its preview reads the file, so only a copy still there takes the update or its ask.
            guard engine.packedCopies(inProfile: folder).contains(where: { $0.id == id }) else { continue }
            guard found.id == id else {
                Log.line("extension update for \(id) brought \(found.id), so nothing installs")
                offered.failure = .wrongExtension
                break
            }
            switch UpdatePlan.step(installed: copy.version, found: found.version, more: found.added, approved: state.approved[id], declined: state.declined[id]) {
            case .current:
                continue
            case .ask:
                waits = true
                change {
                    $0.waiting[id] = found.version
                    $0.added[id] = found.added
                }
                Log.line("extension update waits for the user: \(id) \(found.version) with \(found.added.count) more")
            case .apply:
                switch await profile.installPacked(path) {
                case .success(let made) where made.outcome == .removed:
                    break
                case .success(let made):
                    offered.updated = made
                    Log.line("extension updated: \(id) \(copy.version) to \(made.version)")
                case .failure(let failure):
                    offered.failure = .file(failure)
                    Log.line("extension update failed: \(id) \(failure.code)")
                }
            }
        }
        if let made = offered.updated {
            shared.keep(id, file: path)
            change {
                $0.kept[id] = made.version
                if !waits {
                    $0.waiting[id] = nil
                    $0.added[id] = nil
                    $0.declined[id] = nil
                }
            }
        }
        return offered
    }

    // A Space that opens later still holds the old version, so it takes the kept file the way the loaded Spaces took the download.
    private func catchUp(_ profile: HushProfile) async {
        await profile.extensionsLoaded()
        for copy in engine.packedCopies(inProfile: profile.folder) {
            guard let version = state.kept[copy.id], ChromeVersion.newer(version, than: copy.version), let path = shared.kept(copy.id) else { continue }
            _ = await offer(path, of: copy.id)
        }
    }

    // The user's yes covers the version the prompt named, so every Space that holds the extension takes it with no second ask.
    func update(_ id: String, on page: HushPage, inProfile folder: String?) async -> Result<PackedInstall?, StoreFailure> {
        guard !page.lent else { return .failure(.lent) }
        guard let folder, let profile = engine.profiles[folder] else { return .failure(.file(.privateWindow)) }
        var updated: PackedInstall?
        let failure = await fetch.fetch(id) { [weak self, weak page] file in
            guard let self, let page, let copy = engine.packedCopies(inProfile: folder).first(where: { $0.id == id }) else { return .file(.didntLoad) }
            let found: PackedPreview
            switch await profile.previewPacked(file.path) {
            case .success(let preview): found = preview
            case .failure(let failure): return .file(failure)
            }
            // The user can remove the extension while its preview reads the file, so only a copy still there asks or plans.
            guard engine.packedCopies(inProfile: folder).contains(where: { $0.id == id }) else {
                Log.line("extension update for \(id) found it removed, so nothing installs")
                return nil
            }
            guard found.id == id else {
                Log.line("extension update for \(id) brought \(found.id), so nothing installs")
                return .wrongExtension
            }
            switch UpdatePlan.step(installed: copy.version, found: found.version, more: found.added, approved: state.approved[id], declined: state.declined[id]) {
            case .current:
                change {
                    $0.waiting[id] = nil
                    $0.added[id] = nil
                }
                return nil
            case .ask:
                let yes = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                    let answer = StoreAnswer { yes, _ in done.resume(returning: yes) }
                    page.askAboutExtension(found.name, kinds: found.added, verb: .update) { yes, _ in answer.give(yes, false) }
                }
                guard yes else {
                    Log.line("extension update turned down: \(id) \(found.version)")
                    return nil
                }
                change { $0.approved[id] = found.version }
            case .apply:
                break
            }
            let offered = await offer(file.path, of: id)
            updated = offered.updated
            return offered.updated == nil ? offered.failure : nil
        }
        if let failure { return .failure(failure) }
        return .success(updated)
    }
}
