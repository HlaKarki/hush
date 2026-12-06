import Foundation

// A Little window open at the last save. A quit adds the engine's id for its closed window, which brings its page back with its history.
public struct SavedLittle: Codable, Equatable, Sendable {
    public var space: String
    public var url: String
    public var frame: WindowFrame
    public var window: Int?

    public init(space: String, url: String, frame: WindowFrame, window: Int? = nil) {
        self.space = space
        self.url = url
        self.frame = frame
        self.window = window
    }

    // A Chromium engine acts on a debug address before the page commits, so a window saved on one would crash or quit the browser at every launch.
    public static func reopen(_ saved: [SavedLittle], spaces: Set<String>) -> [SavedLittle] {
        saved.filter { little in
            guard spaces.contains(little.space), let url = URL(string: little.url), url.scheme != nil else { return false }
            return !DebugURL.matches(little.url)
        }
    }
}
