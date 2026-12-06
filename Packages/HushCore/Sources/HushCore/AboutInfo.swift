import Foundation

// The lines under the name in About Hush. A build made outside a git checkout has no commit, so each part can be missing.
public enum AboutInfo {
    public static func message(version: String?, commit: String?, engine: String) -> String {
        let build: String? = switch (clean(version), clean(commit)) {
        case let (version?, commit?): "Version \(version) (\(commit))"
        case let (version?, nil): "Version \(version)"
        case let (nil, commit?): commit
        case (nil, nil): nil
        }
        return [build, engine].compactMap { $0 }.joined(separator: "\n")
    }

    private static func clean(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
