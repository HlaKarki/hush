import Foundation

// Arc's Copy URL as Markdown: the shown page as a link that pastes whole into notes.
public enum MarkdownLink {
    public static func text(title: String?, url: String) -> String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let label = (trimmed.isEmpty ? url : trimmed)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        let target = url.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        return "[\(label)](\(target))"
    }
}
