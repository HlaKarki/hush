// What a double-click on the title bar does, from System Settings > Desktop & Dock > "Double-click a window's title bar to".
public enum TitleBarAction: String, Sendable {
    case zoom, minimize, none

    // macOS writes AppleActionOnDoubleClick once the user changes the choice, and an older macOS wrote only AppleMiniaturizeOnDoubleClick.
    // Fill joined the list in macOS 15, and Hush's zoom already fills the screen's visible area, so it zooms too.
    public static func from(action: String?, legacyMinimize: Bool) -> TitleBarAction {
        switch action {
        case "Minimize": .minimize
        case "None": .none
        case "Maximize", "Fill": .zoom
        default: legacyMinimize ? .minimize : .zoom
        }
    }
}
