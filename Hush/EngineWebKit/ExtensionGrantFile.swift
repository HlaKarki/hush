import Foundation
import HushCore
import WebKit

// WebKit leaves a context's grants and denials for the app to keep, so each profile's live in a file beside its extension list.
@MainActor
final class ExtensionGrantFile {
    private let file: URL?
    private var saved: [String: ExtensionGrants] = [:]
    private var stopped = false
    // What only a private tab granted, so a save leaves it out and the last private window's close takes it back.
    private var privately: [String: (permissions: Set<String>, sites: Set<String>)] = [:]
    nonisolated(unsafe) private var watching: [NSObjectProtocol] = []

    private static let changes: [Notification.Name] = [
        WKWebExtensionContext.permissionsWereGrantedNotification, WKWebExtensionContext.permissionsWereDeniedNotification,
        WKWebExtensionContext.grantedPermissionsWereRemovedNotification, WKWebExtensionContext.deniedPermissionsWereRemovedNotification,
        WKWebExtensionContext.permissionMatchPatternsWereGrantedNotification, WKWebExtensionContext.permissionMatchPatternsWereDeniedNotification,
        WKWebExtensionContext.grantedPermissionMatchPatternsWereRemovedNotification, WKWebExtensionContext.deniedPermissionMatchPatternsWereRemovedNotification,
    ]

    // The notes name only the context, so the owner says which extension it is, or nil for one it no longer holds.
    init(dir: URL?, id: @escaping @MainActor (WKWebExtensionContext) -> String?) {
        file = dir?.appending(path: "web-extension-grants.json")
        if let file, FileManager.default.fileExists(atPath: file.path) { read(file) }
        guard file != nil else { return }
        watching = Self.changes.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let context = note.object as? WKWebExtensionContext, let found = id(context) else { return }
                    self.keep(context, as: found)
                }
            }
        }
    }

    deinit { for token in watching { NotificationCenter.default.removeObserver(token) } }

    // A file Hush can't open would read as empty and the first write would replace every extension's grants, so it moves aside as a broken one does.
    private func read(_ file: URL) {
        let files = FileManager.default
        let aside = file.deletingPathExtension().appendingPathExtension("broken.json")
        let data: Data
        do { data = try Data(contentsOf: file) } catch {
            return moveAside(file, to: aside, "the saved grants couldn't be opened (\((error as NSError).code))")
        }
        guard let found = ExtensionGrants.file(data) else { return moveAside(file, to: aside, "the saved grants were unreadable") }
        saved = found.kept
        guard !found.unreadable.isEmpty else { return }
        let some = "the saved grants of \(found.unreadable.count) of \(found.unreadable.count + found.kept.count) extensions were unreadable"
        try? files.removeItem(at: aside)
        // A write would drop the unreadable records that no copy keeps, so the file stays as it is.
        do { try files.copyItem(at: file, to: aside) } catch {
            stopped = true
            return Log.line("extensions: \(some) and couldn't be copied aside (\((error as NSError).code)), so Hush saves no grants this launch")
        }
        Log.line("extensions: \(some), so a copy moved aside and those get only what their manifests require")
        save()
    }

    private func moveAside(_ file: URL, to aside: URL, _ why: String) {
        try? FileManager.default.removeItem(at: aside)
        do { try FileManager.default.moveItem(at: file, to: aside) } catch {
            stopped = true
            return Log.line("extensions: \(why) and couldn't move aside (\((error as NSError).code)), so Hush saves no grants this launch")
        }
        Log.line("extensions: \(why), so they moved aside and each extension gets only what its manifest requires")
    }

    // A load grants the manifest's asks, so a context gets its saved state in their place before the controller loads it.
    func restore(_ context: WKWebExtensionContext, as id: String) {
        privately[id] = nil
        let made = context.webExtension
        let asked = made.allRequestedMatchPatterns.union(made.optionalPermissionMatchPatterns)
        let wanted = ExtensionGrants.restored(saved[id], permissions: Set(made.requestedPermissions.map(\.rawValue)),
                                              optional: Set(made.optionalPermissions.map(\.rawValue)), sites: Set(made.allRequestedMatchPatterns.map(\.string)),
                                              asks: { site in (try? WKWebExtension.MatchPattern(string: site)).map { pattern in asked.contains { $0.matches(pattern) } } ?? false },
                                              allHosts: made.optionalPermissionMatchPatterns.contains(where: \.matchesAllHosts), at: Date())
        context.grantedPermissions = Dictionary(uniqueKeysWithValues: wanted.permissions.granted.map { (WKWebExtension.Permission(rawValue: $0.key), $0.value) })
        context.deniedPermissions = Dictionary(uniqueKeysWithValues: wanted.permissions.denied.map { (WKWebExtension.Permission(rawValue: $0.key), $0.value) })
        context.grantedPermissionMatchPatterns = Self.patterns(wanted.sites.granted)
        context.deniedPermissionMatchPatterns = Self.patterns(wanted.sites.denied)
        context.hasRequestedOptionalAccessToAllHosts = wanted.allHosts
        write(wanted, as: id)
    }

    func forget(_ id: String) {
        privately[id] = nil
        guard saved.removeValue(forKey: id) != nil else { return }
        save()
    }

    func grantedPrivately(_ id: String, permissions: Set<String>, sites: Set<String>) {
        let held = privately[id] ?? ([], [])
        privately[id] = (held.permissions.union(permissions), held.sites.union(sites))
    }

    // A grant on a main page saves as usual, so it no longer counts as private.
    func grantedPublicly(_ id: String, permissions: Set<String>, sites: Set<String>) {
        guard let held = privately[id] else { return }
        privately[id] = (held.permissions.subtracting(permissions), held.sites.subtracting(sites))
    }

    // A change to a context saves it at once, so the private grants stay known until every context has lost them.
    func endPrivate(_ take: (_ id: String, _ permissions: Set<String>, _ sites: Set<String>) -> Void) {
        for (id, held) in privately { take(id, held.permissions, held.sites) }
        privately = [:]
    }

    private func keep(_ context: WKWebExtensionContext, as id: String) {
        let made = context.webExtension
        let now = ExtensionGrants(
            permissions: .init(granted: Dictionary(uniqueKeysWithValues: context.grantedPermissions.map { ($0.key.rawValue, $0.value) }),
                               denied: Dictionary(uniqueKeysWithValues: context.deniedPermissions.map { ($0.key.rawValue, $0.value) }),
                               required: made.requestedPermissions.map(\.rawValue).sorted()),
            sites: .init(granted: Self.strings(context.grantedPermissionMatchPatterns), denied: Self.strings(context.deniedPermissionMatchPatterns),
                         required: made.allRequestedMatchPatterns.map(\.string).sorted()),
            allHosts: context.hasRequestedOptionalAccessToAllHosts)
        let held = privately[id]
        write(now.leaving(permissions: held?.permissions ?? [], sites: held?.sites ?? []), as: id)
    }

    private func write(_ grants: ExtensionGrants, as id: String) {
        guard file != nil, saved[id] != grants else { return }
        saved[id] = grants
        save()
    }

    private func save() {
        guard let file, !stopped else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(saved) else { return }
        do { try data.write(to: file, options: .atomic) } catch {
            Log.line("FAIL the extension grants weren't saved: \((error as NSError).code)")
        }
    }

    private static func patterns(_ strings: [String: Date]) -> [WKWebExtension.MatchPattern: Date] {
        var made: [WKWebExtension.MatchPattern: Date] = [:]
        for (string, date) in strings {
            if let pattern = try? WKWebExtension.MatchPattern(string: string) { made[pattern] = date }
        }
        return made
    }

    private static func strings(_ patterns: [WKWebExtension.MatchPattern: Date]) -> [String: Date] {
        var made: [String: Date] = [:]
        for (pattern, date) in patterns { made[pattern.string] = date }
        return made
    }
}
