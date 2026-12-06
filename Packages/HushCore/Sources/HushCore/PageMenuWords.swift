// A menu item reads the way Chrome's does and Hush has no Share anywhere else, so WebKit's items take Chrome's words and Share goes.
public enum PageMenuWords {
    public enum Word: Equatable, Sendable { case keep, drop, title(String), check(String, on: Bool), search }

    public static func word(_ id: String?, _ title: String) -> Word {
        let prefix = "WKMenuItemIdentifier"
        guard let id, id.hasPrefix(prefix) else { return .keep }
        let media = title.contains("Audio") ? "Audio" : "Video"
        switch id.dropFirst(prefix.count) {
        case "OpenLinkInNewWindow": return .title("Open Link in New Tab")
        case "OpenImageInNewWindow": return .title("Open Image in New Tab")
        case "OpenMediaInNewWindow": return .title("Open \(media) in New Tab")
        case "DownloadLinkedFile": return .title("Save Link As…")
        case "DownloadImage": return .title("Save Image As…")
        case "DownloadMedia": return .title("Save \(media) As…")
        case "CopyLink": return .title("Copy Link Address")
        case "CopyMediaLink": return .title("Copy \(media) Address")
        case "CopyLinkWithHighlight": return .title("Copy Link to Highlight")
        case "InspectElement": return .title("Inspect")
        // WebKit names a toggle by what a pick does next, so its verb gives the state Chrome shows as a check.
        case "ShowHideMediaControls": return .check("Show All Controls", on: title.hasPrefix("Hide"))
        case "TogglePictureInPicture": return .check("Picture in Picture", on: title.hasPrefix("Exit"))
        case "ShareMenu": return .drop
        case "SearchWeb": return .search
        // Hush opens a New Window item's page as a tab, so the item says so.
        case let name where name.hasSuffix("InNewWindow"): return .title(title.replacingOccurrences(of: "in New Window", with: "in New Tab"))
        default: return .keep
        }
    }

    // WebKit's menu over a page's bare part holds only Back, Forward, Reload or Stop and Inspect, where Chromium's adds Save As, Print and View Page Source.
    public static func bare(_ items: [(id: String?, title: String)]) -> Bool {
        let prefix = "WKMenuItemIdentifier"
        let page: Set<Substring> = ["GoBack", "GoForward", "Reload", "Stop", "InspectElement"]
        return !items.isEmpty && items.allSatisfy { item in
            // AppKit names an item made in code with no identifier after its action, so Hush's own Inspect reads as "inspectPicked:".
            guard let id = item.id, id.hasPrefix(prefix) else { return ["", "Stop", "Inspect"].contains(item.title) }
            return page.contains(id.dropFirst(prefix.count))
        }
    }
}
