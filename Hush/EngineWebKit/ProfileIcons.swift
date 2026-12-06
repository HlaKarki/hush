import AppKit
import CryptoKit
import HushCore
import WebKit

extension HushProfile {
    func setFavicon(_ png: Data, for page: URL) async -> Bool {
        guard let image = NSImage(data: png) else { return false }
        store(image, png: png, as: Self.iconKey(page))
        return true
    }

    // A file read waits off the main thread, and a key with no file is remembered, so a row that has no icon asks the disk once.
    func icon(for url: URL) async -> NSImage? {
        for key in [Self.iconKey(url)] + (url.host().map { ["host:" + $0] } ?? []) {
            if let image = icons[key] { return image }
            guard !absentIcons.contains(key), let file = iconFile(key) else { continue }
            let data = await Task.detached(priority: .utility) { try? Data(contentsOf: file) }.value
            if let image = icons[key] { return image }
            if let data, let image = NSImage(data: data) {
                icons[key] = image
                return image
            }
            absentIcons.insert(key)
        }
        return nil
    }

    func iconMissing(_ icon: URL) -> Bool { missingIcons.contains(icon.absoluteString.hashValue) }
    func iconMissed(_ icon: URL) { missingIcons.insert(icon.absoluteString.hashValue) }
    func forgetMissingIcons() { missingIcons.removeAll() }

    func keepIcon(_ image: NSImage, for url: URL) {
        let png = image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        store(image, png: png, as: Self.iconKey(url))
        if let host = url.host() { store(image, png: png, as: "host:" + host) }
    }

    // Chromium keeps icons in the profile's Favicons database through a relaunch, so WebKit's go to files in the profile's folder.
    private func store(_ image: NSImage, png: Data?, as key: String) {
        icons[key] = image
        guard let png, let file = iconFile(key) else { return }
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? png.write(to: file, options: .atomic)
        }
    }

    private func iconFile(_ key: String) -> URL? {
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir?.appending(path: "Icons").appending(path: name + ".png")
    }

    private static func iconKey(_ url: URL) -> String { url.withoutFragment }
}
