import Foundation

// A row of the Back and Forward menus. NSMenu never truncates a title, so a long news headline would stretch the
// menu across the screen.
public enum HistoryLabel {
    public static let limit = 60

    public static func text(title: String?, url: String?) -> String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let label = !trimmed.isEmpty ? trimmed : (url ?? "Untitled")
        return label.count > limit ? label.prefix(limit - 1) + "…" : label
    }
}
