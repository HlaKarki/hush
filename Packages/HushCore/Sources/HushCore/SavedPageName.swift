import Foundation
import UniformTypeIdentifiers

// Save Page As names the file the way Chromium's save panel does: the page's title, or its address's last part when the title is
// empty or only repeats the address.
public enum SavedPageName {
    public static func name(title: String?, url: URL?, type: String) -> String {
        let shown = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let repeatsAddress = url.map { shown == $0.absoluteString || shown == $0.host() } ?? false
        var base = clean(shown.isEmpty || repeatsAddress ? fromAddress(url) : shown)
        if base.isEmpty { base = "Page" }
        // A file name holds at most 255 bytes on APFS, so the base is cut a whole character at a time.
        let room = 255 - type.utf8.count - 1
        while base.utf8.count > room { base.removeLast() }
        return "\(base).\(type)"
    }

    // WebKit's suggested name adds the type's extension to any name, so a file shown on its own is named as Chromium's save_package.cc names it.
    public static func file(url: URL?, mime: String) -> String {
        let last = url?.lastPathComponent ?? ""
        var base = clean(!last.isEmpty && last != "/" ? last : (url?.host() ?? ""))
        if base.isEmpty { base = "download" }
        let ext = (base as NSString).pathExtension
        if ext.isEmpty, let own = UTType(mimeType: mime)?.preferredFilenameExtension { return fit(base, own) }
        if let text = textExtensions[mime.lowercased()], !known(ext) { return fit(base, text) }
        return fit(base, nil)
    }

    // SavePackage's ExtensionForMimeType lists only these, so any other type keeps the name it has.
    private static let textExtensions = ["text/html": "html", "text/xml": "xml", "application/xhtml+xml": "xhtml", "text/plain": "txt", "text/css": "css"]

    private static func known(_ ext: String) -> Bool { !ext.isEmpty && UTType(filenameExtension: ext).map { !$0.isDynamic } == true }

    private static func fit(_ base: String, _ ext: String?) -> String {
        var base = base
        let room = 255 - (ext.map { $0.utf8.count + 1 } ?? 0)
        while base.utf8.count > room { base.removeLast() }
        return ext.map { "\(base).\($0)" } ?? base
    }

    private static func fromAddress(_ url: URL?) -> String {
        guard let url else { return "" }
        let last = url.lastPathComponent
        if !last.isEmpty, last != "/" { return (last as NSString).deletingPathExtension }
        return (url.host() ?? "").replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
    }

    // Finder shows a slash as a colon and a colon can't sit in a path, so both become underscores like control characters do.
    private static func clean(_ text: String) -> String {
        let swapped = String(text.unicodeScalars.map { scalar -> Character in
            scalar == "/" || scalar == ":" || CharacterSet.controlCharacters.contains(scalar) ? "_" : Character(scalar)
        })
        // A leading dot hides the file in Finder, so the name starts at the first other character.
        return String(swapped.drop { $0 == "." }).trimmingCharacters(in: .whitespaces)
    }
}
