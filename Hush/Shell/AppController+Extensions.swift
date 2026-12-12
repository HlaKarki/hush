import AppKit
import HushCore

extension AppController {
    // A private window's page has no Space to share from, so it answers nil.
    func space(of page: HushPage) -> Space? {
        guard !page.profile.isPrivate else { return nil }
        if let id = everySpaceTabs.first(where: { $0.pages.values.contains { $0 === page } })?.space.id {
            return spaces.list.first { $0.id == id }
        }
        if let little = littles.first(where: { $0.page === page }) { return little.isPrivate ? nil : little.space }
        guard let id = popups.first(where: { $0.page === page })?.space else { return nil }
        return spaces.list.first { $0.id == id }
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

    func extensionRemoved(_ id: String, _ name: String, everywhere: Bool, from space: String) {
        defer { sharedExtensions.dropUnheldFiles() }
        guard sharedExtensions.shares.isShared(id) else { return }
        let all = spaces.list.map(\.id)
        let group = spaces.group(space)
        sharedExtensions.change { $0.removed(id, from: group, everywhere: everywhere, spaces: all) }
        guard everywhere else { return }
        settleExtensions(except: space)
        toast?.show("Removed \(name) from all Spaces", .removed)
    }

    // A profile that hasn't loaded this launch settles when it loads.
    func settleExtensions(except space: String) {
        let skip = spaces.list.first { $0.id == space }?.profile
        for folder in Set(spaces.list.compactMap(\.profile)) where folder != skip {
            guard let profile = engine.profiles[folder] else { continue }
            sharedExtensions.settle(profile)
        }
    }

    func shareable(_ id: String) -> (shared: Bool, name: String, space: String)? {
        // A SpaceTabs' Space can be a copy from before its profile loaded, so the folder comes from the list.
        guard spaces.profileCount > 1, let shown = (acting.guest?.tabs ?? acting.current)?.space.id,
              let space = spaces.list.first(where: { $0.id == shown }), let folder = space.profile,
              let item = engine.profiles[folder]?.installedExtensions().first(where: { $0.id == id }) else { return nil }
        if sharedExtensions.shares.isShared(id) { return (true, item.name, space.id) }
        return sharedExtensions.canShare(item) ? (false, item.name, space.id) : nil
    }

    func toggleShare(_ id: String) {
        guard let found = shareable(id) else { return }
        guard found.shared else { return extensionAdded(id, found.name, everywhere: true, in: found.space) }
        let all = spaces.list.map(\.id)
        let group = spaces.group(found.space)
        sharedExtensions.change { $0.unshare(id, keep: group, spaces: all) }
        settleExtensions(except: found.space)
        toast?.show("Removed \(found.name) from other Spaces", .removed)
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
        guard let front = shown.front, front.tabs.browser.profile === profile else { return turnDown("its Space isn't showing") }
        guard let page = front.tabs.pages[front.id] else { return turnDown("no tab is showing") }
        let shownURL = page.url
        let inExtension = shown.extensionPopups?.shown?.popup.id == ask.id
            || (shownURL?.scheme == "chrome-extension" && shownURL?.host() == ask.id)
            || HushEngine.showsExtensions(shownURL)
        guard inExtension else { return turnDown("the user isn't in the extension") }
        page.askAboutExtension(ask.name, kinds: ask.messages, verb: .grant) { yes, _ in done(yes) }
    }
}
