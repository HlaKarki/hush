import AppKit
import HushCore

extension AppController {
    // A private window's page has no Space to share from, so it answers nil.
    func space(of page: HushPage) -> Space? {
        guard !page.profile.isPrivate else { return nil }
        if let id = everySpaceTabs.first(where: { $0.pages.values.contains { $0 === page } })?.space.id {
            return spaces.list.first { $0.id == id }
        }
        if let little = littles.first(where: { $0.page === page }) { return little.space }
        guard let id = popups.first(where: { $0.page === page })?.space else { return nil }
        return spaces.list.first { $0.id == id }
    }

    // The Extensions page shows in a main or a private window, and a private page still belongs to the Space its window shows.
    func extensionSpace(of page: HushPage) -> Space? {
        if let id = everySpaceTabs.first(where: { $0.pages.values.contains { $0 === page } })?.space.id {
            return spaces.list.first { $0.id == id }
        }
        return space(of: page)
    }

    // The engine adds the extension to the profile the user answered in, so only the other profiles settle.
    func extensionAdded(_ id: String, _ name: String, everywhere: Bool, in space: String, folder: String? = nil) {
        if let folder { sharedExtensions.remember(id, folder: folder) }
        let group = spaces.group(space)
        guard everywhere else { return sharedExtensions.change { $0.added(id, in: group) } }
        let path = sharedExtensions.folder(of: id)
        sharedExtensions.change { $0.share(id, name: name, path: path) }
        settleExtensions(except: space)
        toast?.show("Added \(name) to all Spaces", .done)
    }

    func extensionRemoved(_ id: String, _ name: String, from space: String) {
        defer { sharedExtensions.dropUnheldFiles() }
        let group = spaces.group(space)
        // A Space that never held it owes no removal, so the file doesn't keep one that nothing would clear.
        let holding = spaces.list.filter { other in
            other.profile.map { engine.presence(of: id, inProfile: $0).held } == true || sharedExtensions.shares.wants(id, in: spaces.group(other.id))
        }.map(\.id)
        sharedExtensions.change { $0.removeEverywhere(id, keep: group, spaces: holding) }
        settleExtensions(except: space)
        toast?.show("Removed \(name)", .removed)
    }

    // A profile that hasn't loaded this launch settles when it loads.
    func settleExtensions(except space: String) {
        let skip = spaces.list.first { $0.id == space }?.profile
        for folder in Set(spaces.list.compactMap(\.profile)) where folder != skip {
            guard let profile = engine.profiles[folder] else { continue }
            sharedExtensions.settle(profile)
        }
    }

    // One line for each group of Spaces that share a profile, in Space bar order.
    func extensionSpaces(_ id: String, for page: HushPage) -> (spaces: [[String: Any]], later: Bool) {
        var seen: Set<String> = []
        var lines: [[String: Any]] = []
        let source = sharedExtensions.folder(of: id) != nil
        for space in spaces.list where !seen.contains(space.id) {
            let group = spaces.group(space.id)
            seen.formUnion(group)
            let presence = space.profile.map { engine.presence(of: id, inProfile: $0) } ?? (held: false, off: false)
            let on = presence.held ? !presence.off : sharedExtensions.shares.wants(id, in: group)
            lines.append(["space": space.id, "names": group.compactMap { id in spaces.list.first { $0.id == id }?.name }, "on": on,
                          "can": presence.held || source])
        }
        return (lines, sharedExtensions.shares.shared.first { $0.id == id }?.later ?? false)
    }

    // Turning it on in a group that lacks it adds it from the kept file or folder, and turning it off in one that was owed a shared install leaves it out.
    func setExtension(_ id: String, on: Bool, in space: Space) async -> String? {
        let group = spaces.group(space.id)
        guard let profile = try? await spaces.profile(for: space) else { return "Hush couldn't open \(space.name)." }
        await profile.extensionsLoaded()
        if profile.heldExtensionIDs().contains(id) {
            return await profile.setExtension(id, on: on) ? nil : "Hush couldn't turn it \(on ? "on" : "off") in \(space.name)."
        }
        guard on else {
            let all = spaces.list.map(\.id)
            sharedExtensions.change { $0.removed(id, from: group, everywhere: false, spaces: all) }
            return nil
        }
        guard let path = sharedExtensions.folder(of: id) else { return "Add it in that Space from its folder." }
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &folder) else { return "Add it in that Space from its folder." }
        if folder.boolValue {
            let made = await profile.installUnpacked(path)
            guard made.ok else { return "Hush couldn't add it to \(space.name)." }
            extensionAdded(made.id, profile.installedExtensions().first { $0.id == made.id }?.name ?? id, everywhere: false, in: space.id, folder: path)
            return nil
        }
        switch await installExtension(fromFile: path, in: space, fromStore: extensionUpdates.fromStore(id)) {
        case .success: return nil
        case .failure: return "Hush couldn't add it to \(space.name)."
        }
    }

    // On makes the extension a shared one that leaves the Spaces without it as they are, and off keeps a Space made later from getting it.
    func setExtensionLater(_ id: String, on: Bool) -> String? {
        let known = sharedExtensions.shares.shared.first { $0.id == id }
        let path = sharedExtensions.folder(of: id)
        if on, known == nil, path == nil { return "Add it again from its folder first, since Hush has no copy to give a new Space." }
        let name = known?.name ?? engine.profiles.values.lazy.compactMap { $0.installedExtensions().first { $0.id == id }?.name }.first ?? id
        let lacking = spaces.list.filter { space in
            guard let folder = space.profile else { return true }
            return !engine.presence(of: id, inProfile: folder).held
        }.map(\.id)
        sharedExtensions.change { $0.setLater(id, name: name, path: known?.path ?? path, on: on, lacking: lacking) }
        return nil
    }

    // The engine names the window the user used last, even for an agent page's ask, so the ask reaches the user only where the
    // extension shows: its open popup or its page in the shown tab, or its own page in a pop-up window.
    func extensionGrantAsked(_ ask: ExtensionGrantAsk, profile: HushProfile, window asking: NSWindow?,
                                     done: @escaping (Bool) -> Void) {
        func turnDown(_ reason: String) {
            Log.line("extension permission ask from \(ask.name) turned down: \(reason)")
            done(false)
        }
        let own = popups.first { popup in
            guard popup.window === asking, popup.browser.profile === profile else { return false }
            return popup.page?.url?.scheme == "chrome-extension" && popup.page?.url?.host() == ask.id
        }
        if let page = own?.page { return page.askAboutExtension(ask.name, kinds: ask.messages, verb: .grant) { yes, _ in done(yes) } }
        guard let asking, let shown = windows.first(where: { $0.shownBrowser?.window === asking }) else { return turnDown("not the user's window") }
        guard let front = shown.front, front.tabs.browser.profile.extensions === profile.extensions else { return turnDown("its Space isn't showing") }
        guard let page = front.tabs.pages[front.id] else { return turnDown("no tab is showing") }
        let shownURL = page.url
        let inExtension = shown.extensionPopups?.shown?.popup.id == ask.id
            || (shownURL?.scheme == "chrome-extension" && shownURL?.host() == ask.id)
            || HushEngine.showsExtensions(shownURL)
        guard inExtension else { return turnDown("the user isn't in the extension") }
        page.askAboutExtension(ask.name, kinds: ask.messages, verb: .grant) { yes, _ in done(yes) }
    }
}
