import Foundation

// The loads an extension's rules blocked on one page in one turn, for the face's stand-ins of Chrome's webRequest events.
public struct BlockedLoads: Equatable, Sendable {
    public struct Load: Equatable, Sendable {
        public let url: String
        public var lists: Set<String>
    }

    public private(set) var loads: [Load] = []

    public init() {}

    // WebKit reports one blocked load once for each list that blocked it, so a list already on the load starts a new one.
    public mutating func add(_ url: String, list: String) {
        if let at = loads.lastIndex(where: { $0.url == url && !$0.lists.contains(list) }) {
            loads[at].lists.insert(list)
        } else {
            loads.append(Load(url: url, lists: [list]))
        }
    }

    private static let types: [String: String] = [
        "js": "script", "mjs": "script", "css": "stylesheet",
        "png": "image", "jpg": "image", "jpeg": "image", "gif": "image", "webp": "image", "avif": "image", "svg": "image", "ico": "image", "bmp": "image",
        "woff": "font", "woff2": "font", "ttf": "font", "otf": "font", "eot": "font",
        "mp4": "media", "webm": "media", "mp3": "media", "m4a": "media", "ogg": "media", "wav": "media", "m3u8": "media",
    ]

    // WebKit names no request type for a block, so the type comes from the address's file ending, and the rest read as Chrome's other.
    public static func type(of url: URL) -> String {
        types[url.pathExtension.lowercased()] ?? "other"
    }
}
