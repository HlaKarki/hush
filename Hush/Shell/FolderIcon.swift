import AppKit
import HushCore

// What a folder's row draws before its name: the folder symbol, one of Hush's icons, or one emoji or letter.
@MainActor
enum FolderIcon {
    struct Look {
        let image: NSImage?
        // The symbol's name or the typed character, nil for the plain folder.
        let name: String?
        // An emoji brings its own colors, so only a symbol or a letter takes the folder's color.
        let tints: Bool
    }

    private static var made: [String: Look] = [:]

    // A row asks on every sidebar refresh, so each icon is built once.
    static func look(for stored: String?) -> Look {
        let key = stored ?? ""
        if let look = made[key] { return look }
        let plain = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: "Folder")
        let look: Look
        switch SpaceIcon.shown(stored) {
        case .dot:
            look = Look(image: plain, name: nil, tints: true)
        case .glyph(let glyph):
            let filled = glyph.filled
            look = Look(image: filled?.image ?? plain, name: filled?.name, tints: true)
        case .text(let text):
            look = Look(image: drawn(text), name: text, tints: SpaceInk.takesInk(text))
        }
        made[key] = look
        return look
    }

    private static var tints: [String: NSColor] = [:]

    // Black has no contrast with a dark sidebar, so the tint follows the appearance the way a Space's mark does.
    static func tint(_ color: NSColor?) -> NSColor? {
        guard let color else { return nil }
        let key = SpaceColor.hex(color)
        if let tint = tints[key] { return tint }
        let tint = NSColor(name: nil) { SpaceColor.mark(color, in: $0) }
        tints[key] = tint
        return tint
    }

    private static func drawn(_ text: String) -> NSImage {
        let inked = SpaceInk.takesInk(text)
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            let string = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.black])
            let size = string.size()
            string.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            return true
        }
        image.isTemplate = inked
        image.accessibilityDescription = text
        return image
    }
}
