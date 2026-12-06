import Foundation

// WebKit titles no page that is only a video or audio file, so its row names the file the way Safari's tab does.
public enum MediaName {
    public static func of(_ url: URL) -> String? {
        let path = url.path(percentEncoded: true)
        // A path that ends in a slash names a folder, so it names no file.
        guard ["http", "https", "file"].contains(url.scheme?.lowercased() ?? ""), !path.hasSuffix("/"),
              let last = path.split(separator: "/").last else { return nil }
        let name = (last.removingPercentEncoding ?? String(last)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}
