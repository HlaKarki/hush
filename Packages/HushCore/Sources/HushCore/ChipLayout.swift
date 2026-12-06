import Foundation

public enum ChipLayout {
    // The row never wraps, so the widest chips shrink first, and a chip left too narrow for a title shows its icon alone.
    public static func widths(natural: [CGFloat], room: CGFloat, gap: CGFloat, least: CGFloat, titled: CGFloat, most: CGFloat)
        -> [CGFloat] {
        guard !natural.isEmpty else { return [] }
        let wanted = natural.map { min($0, most) }
        var left = room - gap * CGFloat(wanted.count - 1)
        guard wanted.reduce(0, +) > left else { return wanted }
        let sorted = wanted.sorted()
        var level: CGFloat = 0
        for (index, width) in sorted.enumerated() {
            let share = left / CGFloat(sorted.count - index)
            guard width <= share else {
                level = share.rounded(.down)
                break
            }
            left -= width
            level = width
        }
        return wanted.map { $0 <= level ? $0 : level >= titled ? level : least }
    }
}
