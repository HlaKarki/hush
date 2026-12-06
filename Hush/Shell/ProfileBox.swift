import Foundation
import Security

// The folder macOS keeps other apps out of, which is an app group container named after the signing team.
@MainActor enum ProfileBox {
    private static var groups: [String] {
        guard let task = SecTaskCreateFromSelf(nil) else { return [] }
        return SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String] ?? []
    }

    // The group carries the signing team's prefix, so the build reads its own entitlement for the full name. A build
    // signed without a team has no prefix and never matches.
    static var ownGroup: String? { groups.first { $0.hasSuffix("." + HushEngine.profileGroup) } }

    static var ownEntitled: Bool { ownGroup != nil }

    static var own: URL? {
        // A test's box is its Guard folder, so a test that asks here would open a real build's profile.
        if CommandLine.arguments.contains("--hush-test") {
            Log.line("FAIL a test instance asked for its own build's profile box")
            return nil
        }
        // macOS asks the user before a build without the entitlement opens the folder, so such a build never tries.
        return ownGroup.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    }
}
