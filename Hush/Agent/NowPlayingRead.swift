import Foundation
import HushCore

enum NowPlayingSession {
    case answered(active: Bool, registered: Bool, title: String)
    case timedOut
}

// A test must never take the user's media keys or Control Center, so it reads what the instance itself publishes and never asks macOS which app holds them.
@MainActor
enum NowPlayingRead {
    private static let commands = ["play": "playCommand", "pause": "pauseCommand", "toggle": "togglePlayPauseCommand",
                                   "next": "nextTrackCommand", "previous": "previousTrackCommand"]
    private static let states = ["unknown", "playing", "paused", "stopped", "interrupted"]

    // MediaPlayer loads only for this read, so the user's build never links a framework only a test reads.
    static func read() -> [String: JSON] {
        guard dlopen("/System/Library/Frameworks/MediaPlayer.framework/MediaPlayer", RTLD_LAZY) != nil,
              let infoCenter = shared("MPNowPlayingInfoCenter", "defaultCenter"),
              let commandCenter = shared("MPRemoteCommandCenter", "sharedCommandCenter") else { return ["error": "MediaPlayer is missing"] }
        let info = infoCenter.value(forKey: "nowPlayingInfo") as? [String: Any] ?? [:]
        let state = infoCenter.value(forKey: "playbackState") as? Int ?? 0
        var read: [String: JSON] = [:]
        for (name, getter) in commands {
            guard let command = commandCenter.value(forKey: getter) as? NSObject else { read[name] = .null; continue }
            // MediaPlayer has no public way to list a command's targets, so a missing hasTargets reads null and fails the check.
            let targets = command.responds(to: NSSelectorFromString("hasTargets")) ? JSON(command.value(forKey: "hasTargets") as? Bool ?? false) : .null
            read[name] = ["enabled": JSON(command.value(forKey: "enabled") as? Bool ?? false), "targets": targets]
        }
        return ["info": .object(info.mapValues { JSON(String(describing: $0)) }),
                "state": JSON(states.indices.contains(state) ? states[state] : String(state)), "commands": .object(read)]
    }

    private static func shared(_ name: String, _ getter: String) -> NSObject? {
        let selector = NSSelectorFromString(getter)
        guard let type = NSClassFromString(name) as? NSObject.Type, type.responds(to: selector) else { return nil }
        return type.perform(selector)?.takeUnretainedValue() as? NSObject
    }
}
