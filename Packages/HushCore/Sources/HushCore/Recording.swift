import Foundation

// One acting step of a chat as the page looked right after it. shot and recorded name files in the chat's folder.
public struct RecordedFrame: Codable, Equatable, Sendable {
    public let label: String
    public let url: String?
    public let title: String?
    public var shot: String?
    // A replay's step that broke keeps the error, and recorded is the page the script saw just before that step.
    public let broke: String?
    public var recorded: String?

    public init(label: String, url: String?, title: String?, shot: String?, broke: String? = nil, recorded: String? = nil) {
        self.label = label
        self.url = url
        self.title = title
        self.shot = shot
        self.broke = broke
        self.recorded = recorded
    }

    public static func label(tool: String, args: JSON, site: (String) -> String? = { _ in nil }) -> String {
        ClaudeStream.cut(ClaudeStream.live(tool: tool, input: args, site: site))
    }

    public var address: String {
        guard let url, !url.isEmpty else { return "No page" }
        guard let parsed = URL(string: url), let host = parsed.host(), !host.isEmpty else { return url }
        let path = parsed.path(percentEncoded: false)
        return path == "/" ? host : host + path
    }
}

// A long job could take hundreds of shots, so a chat keeps its first frames up to the cap.
public struct Recording: Equatable, Sendable {
    public static let limit = 200
    public private(set) var frames: [RecordedFrame] = []

    public init(frames: [RecordedFrame] = []) { self.frames = Array(frames.prefix(Self.limit)) }

    public mutating func add(_ frame: RecordedFrame) -> Int? {
        guard frames.count < Self.limit else { return nil }
        frames.append(frame)
        return frames.count - 1
    }

    public mutating func update(_ index: Int, _ change: (inout RecordedFrame) -> Void) {
        guard frames.indices.contains(index) else { return }
        change(&frames[index])
    }

    // A step comes over the socket with any name in shot, so a name that leaves the folder gives no file.
    public static func shot(_ name: String, in folder: URL) -> URL? {
        guard !name.contains("/") else { return nil }
        let file = folder.appending(path: name)
        let inside = file.resolvingSymlinksInPath().deletingLastPathComponent().path == folder.resolvingSymlinksInPath().path
        return inside ? file : nil
    }

    public var opening: Int { frames.lastIndex { $0.broke != nil } ?? 0 }
}
