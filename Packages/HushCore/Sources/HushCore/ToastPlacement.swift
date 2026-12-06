import CoreGraphics

// How far under the page card's top a toast starts, in points from the card's top left.
public enum ToastPlacement {
    public static let margin: CGFloat = 12
    public static let gap: CGFloat = 8

    // taken holds what already sits over the page: a prompt, the hang prompt, the find bar or a page dialog.
    public static func top(toast: CGSize, card: CGSize, taken: [CGRect]) -> CGFloat {
        let left = (card.width - toast.width) / 2 - gap
        let right = (card.width + toast.width) / 2 + gap
        let across = taken.filter { $0.minX < right && $0.maxX > left }
        var top = margin
        // Moving under one prompt can land the toast on the next, so the pass repeats until nothing is in the way.
        while let hit = across.first(where: { $0.minY < top + toast.height + gap && $0.maxY > top - gap }) {
            top = hit.maxY + gap
        }
        return top + toast.height <= card.height - margin ? top : margin
    }
}
