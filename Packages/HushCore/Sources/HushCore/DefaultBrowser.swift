import Foundation

public enum DefaultBrowser {
    // NSWorkspace and Bundle spell one app's folder with or without a trailing slash, so the paths compare once standardized.
    public static func isSelf(opener: URL?, bundle: URL) -> Bool {
        guard let opener, opener.isFileURL else { return false }
        return opener.standardizedFileURL.resolvingSymlinksInPath().path == bundle.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
