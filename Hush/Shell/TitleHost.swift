import AppKit

// The command bar and a recording's page line both show a site after a title, so they build that text in one place.
@MainActor
enum TitleHost {
    static func text(_ title: String, host: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
        ])
        guard !host.isEmpty else { return text }
        text.append(NSAttributedString(string: "  " + host, attributes: [
            .font: NSFont.systemFont(ofSize: size - 2), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
        ]))
        return text
    }
}
