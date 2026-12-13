import CoreGraphics

// Where a prompt sits in the page card, in points from the card's top left.
public enum PromptPlacement {
    public static let margin: CGFloat = 10
    public static let gap: CGFloat = 12

    public static func origin(card: CGSize, prompt: CGSize, click: CGPoint?) -> CGPoint {
        let corner = CGPoint(x: margin, y: margin)
        guard let click else { return corner }
        let x = min(max(click.x - prompt.width / 2, margin), max(card.width - margin - prompt.width, margin))
        let below = click.y + gap
        if below + prompt.height <= card.height - margin { return CGPoint(x: x, y: below) }
        let above = click.y - gap - prompt.height
        return above >= margin ? CGPoint(x: x, y: above) : corner
    }

    // An ask a button opened sits under that button, with its right edge on the button's, and goes above when there is no room below.
    public static func origin(card: CGSize, prompt: CGSize, under box: CGRect) -> CGPoint {
        let corner = CGPoint(x: margin, y: margin)
        let x = min(max(box.maxX - prompt.width, margin), max(card.width - margin - prompt.width, margin))
        let below = box.maxY + gap / 2
        if below + prompt.height <= card.height - margin { return CGPoint(x: x, y: below) }
        let above = box.minY - gap / 2 - prompt.height
        return above >= margin ? CGPoint(x: x, y: above) : corner
    }
}
