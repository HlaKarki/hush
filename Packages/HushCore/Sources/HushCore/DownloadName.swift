import Foundation

// Where a download lands. A name already on disk or held by a download still in flight gets " (1)", " (2)" and so on
// before its extension, the way Chrome names them.
public enum DownloadName {
    public static func free(_ suggested: String, in folder: URL, taken: Set<String>, exists: (URL) -> Bool) -> URL {
        // The engine may hand over a full path, so only the last part names the file.
        var name = (suggested as NSString).lastPathComponent
        if name.isEmpty || name == "." || name == ".." || name == "/" { name = "download" }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var candidate = folder.appending(path: name)
        var copy = 1
        while taken.contains(candidate.path) || exists(candidate) {
            candidate = folder.appending(path: ext.isEmpty ? "\(stem) (\(copy))" : "\(stem) (\(copy)).\(ext)")
            copy += 1
        }
        return candidate
    }
}
