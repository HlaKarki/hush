import Foundation
import HushCore

// The Spaces in spaces.json and the profile behind each one. The shell and AgentHost both open profiles through here.
// Several Spaces can share one profile, and a Space keeps the profile it got when it was made.
@MainActor
final class Spaces {
    private let file: URL
    private unowned let engine: HushEngine
    private(set) var list: [Space]
    private var profiles: [String: ProfileState]
    private var opening: [String: Task<HushProfile, Error>] = [:]
    private var opened: Set<String> = []
    // Called once per profile folder a launch, the first time any of its Spaces opens.
    var onOpen: ((HushProfile) -> Void)?

    init(file: URL, engine: HushEngine) {
        self.file = file
        self.engine = engine
        let loaded = SpaceStore.load(from: file)
        list = loaded.spaces
        profiles = loaded.profiles
        guard let problem = loaded.problem else { return }
        // Writing over a file the user broke would lose the edit, so it moves aside before the defaults get saved.
        Log.line("\(problem). The old file is at \(JSONFile.moveAside(file).path)")
    }

    var general: Space { list[0] }

    func setIcon(_ id: String, _ text: String?) {
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        list[index].icon = SpaceIcon.stored(text)
        save()
    }

    func rename(_ id: String, _ text: String) -> SpaceNameProblem? {
        switch SpaceStore.renamed(list, id: id, to: text) {
        case .failure(let problem): return problem
        case .success(let renamed):
            list = renamed
            save()
            return nil
        }
    }

    // profile is the folder of the Space this one is made from, and nil gives it a profile of its own at its first load.
    func add(_ text: String, color: String, profile: String? = nil) -> Result<Space, SpaceNameProblem> {
        SpaceStore.added(list, name: text, color: color, profile: profile).map { added in
            list = added
            save()
            return added[added.count - 1]
        }
    }

    func sharing(_ id: String) -> [Space] { SpaceStore.sharing(id, in: list) }

    // The Space and the others on its profile, in Space bar order.
    func group(_ id: String) -> [String] {
        let others = Set(sharing(id).map(\.id))
        return list.filter { $0.id == id || others.contains($0.id) }.map(\.id)
    }

    func spaces(on folder: String) -> [Space] { list.filter { $0.profile == folder } }

    // A Space with no profile yet gets its own at its first load.
    var profileCount: Int { Set(list.map { $0.profile ?? "space:" + $0.id }).count }

    // General holds the profile from before Spaces existed and Hush always needs one Space, so it stays.
    func remove(_ id: String) {
        guard id != general.id else { return }
        let folder = list.first { $0.id == id }?.profile
        list.removeAll { $0.id == id }
        // A profile no Space uses gets deleted, so its marks go with it.
        if let folder, spaces(on: folder).isEmpty { profiles[folder] = nil }
        save()
    }

    // A Space with no saved color takes its color from its place, so each one saves the color it showed before the move.
    func move(_ id: String, to place: Int, colors: (Space, Int) -> String) {
        guard SpaceStore.moved(list, id: id, to: place).map(\.id) != list.map(\.id) else { return }
        var pinned = list
        for index in pinned.indices where pinned[index].color == nil { pinned[index].color = colors(pinned[index], index) }
        list = SpaceStore.moved(pinned, id: id, to: place)
        save()
    }

    func setColor(_ id: String, _ hex: String) {
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        list[index].color = hex
        save()
    }

    func setSites(_ id: String, _ sites: [String]) {
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        list[index].sites = sites
        save()
    }

    func arcHistoryMark(folder: String, arcProfile: String) -> Int64 {
        profiles[folder]?.arcHistory?[arcProfile] ?? 0
    }

    func setArcHistoryMark(folder: String, arcProfile: String, to mark: Int64) {
        var state = profiles[folder] ?? ProfileState()
        state.arcHistory = (state.arcHistory ?? [:]).merging([arcProfile: mark]) { $1 }
        profiles[folder] = state
        save()
    }

    func claimSite(_ text: String, for id: String) {
        list = SiteList.claim(text, for: id, in: list)
        save()
    }

    private func save() {
        do { try SpaceStore.save(list, profiles: profiles, to: file) } catch { Log.line("FAIL spaces.json write failed: \(error)") }
    }

    func find(_ query: String) -> Space? { SpaceStore.find(query, in: list) }

    // The two failures an agent verb answers with when a Space is wrong or its profile won't load.
    func named(_ query: String) throws -> Space {
        guard let space = find(query) else {
            throw ControlFailure("unknown_space", "no Space \(query), the Spaces are \(list.map(\.name).joined(separator: ", "))")
        }
        return space
    }

    func profileForAgent(of space: Space) async throws -> HushProfile {
        do { return try await profile(for: space) } catch {
            throw ControlFailure("profile_failed", "the \(space.name) profile failed to load: \(error)")
        }
    }

    func isLoaded(_ space: Space) -> Bool { space.profile.map { engine.profiles[$0] != nil } ?? false }

    // Two tasks can ask for a new Space at once, and Spaces on one profile can open together, so each folder loads once
    // and only one profile gets made.
    func folder(of space: Space) async throws -> String {
        if let saved = list.first(where: { $0.id == space.id })?.profile { return saved }
        return try await profile(for: space).folder
    }

    func profile(for space: Space) async throws -> HushProfile {
        // A caller's Space can be a copy from before its first load, so the folder comes from the list.
        let key = list.first { $0.id == space.id }?.profile ?? space.profile ?? "space:" + space.id
        if let pending = opening[key] { return try await pending.value }
        let load = Task { try await self.open(space) }
        opening[key] = load
        defer { opening[key] = nil }
        return try await load.value
    }

    private func open(_ space: Space) async throws -> HushProfile {
        var folder = list.first { $0.id == space.id }?.profile ?? space.profile
        // General takes over the profile Hush made before Spaces existed, so the user's first logins carry over.
        if folder == nil, space.id == general.id {
            let claimed = Set(list.compactMap(\.profile))
            folder = engine.profileFolders.first { !claimed.contains($0) }
        }
        let profile = try await engine.profile(folder: folder, name: space.name)
        var changed = false
        if let index = list.firstIndex(where: { $0.id == space.id }), list[index].profile != profile.folder {
            list[index].profile = profile.folder
            changed = true
        }
        if (profiles[profile.folder]?.searchSeed ?? 0) < SiteSearch.seedVersion {
            seedSiteSearch(profile)
            profiles[profile.folder, default: ProfileState()].searchSeed = SiteSearch.seedVersion
            changed = true
        }
        if changed { save() }
        if opened.insert(profile.folder).inserted { onOpen?(profile) }
        return profile
    }

    // A refused starter still counts as seeded, so one bad site can't retry on every launch.
    private func seedSiteSearch(_ profile: HushProfile) {
        let missing = SiteSearch.seeds(have: profile.siteSearches())
        for site in missing {
            do { try profile.addSiteSearch(site) } catch { Log.line("FAIL site search \(site.keyword) refused: \(error)") }
        }
        Log.line("site search seeded \(missing.count) starters into \(profile.folder)")
    }
}
