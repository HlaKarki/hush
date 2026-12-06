import AppKit

// A site's icon lives in its Space's profile, so each favorite's icon is also kept as a PNG for the launches where that profile hasn't loaded.
@MainActor
final class FavoriteIcons {
    private let folder: URL
    private var read: [String: NSImage] = [:]
    private var written: [String: NSImage] = [:]
    // The folder is swept when the set of favorites changes, and once at the first save of a launch.
    private var kept: Set<String>?

    init(folder: URL) { self.folder = folder }

    private static let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))

    // A tab id comes from tabs.json, so it's escaped before it names a file.
    private func file(_ id: String) -> URL {
        folder.appending(path: (id.addingPercentEncoding(withAllowedCharacters: Self.plain) ?? "") + ".png")
    }

    func icon(_ id: String) -> NSImage? {
        if let icon = written[id] ?? read[id] { return icon }
        guard let icon = NSImage(contentsOf: file(id)) else { return nil }
        read[id] = icon
        return icon
    }

    // Runs with each save of tabs.json, so only an icon that changed is written and a tile that's gone loses its file.
    func keep(_ icons: [String: NSImage], favorites: Set<String>) {
        let files = FileManager.default
        if !icons.isEmpty { try? files.createDirectory(at: folder, withIntermediateDirectories: true) }
        for (id, icon) in icons where written[id] !== icon {
            guard let data = icon.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) else { continue }
            do {
                try data.write(to: file(id), options: .atomic)
                written[id] = icon
            } catch {
                Log.line("a favorite's icon wasn't saved: \(error.localizedDescription)")
            }
        }
        guard favorites != kept else { return }
        kept = favorites
        written = written.filter { favorites.contains($0.key) }
        read = read.filter { favorites.contains($0.key) }
        let wanted = Set(favorites.map { file($0).lastPathComponent })
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where !wanted.contains(name) {
            try? files.removeItem(at: folder.appending(path: name))
        }
    }
}
