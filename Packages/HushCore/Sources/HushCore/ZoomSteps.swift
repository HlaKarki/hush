// Chrome's zoom steps, so a site zoomed in Chrome lands on a step in Hush too.
public enum ZoomSteps {
    public static let all: [Double] = [0.25, 1.0 / 3, 0.5, 2.0 / 3, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5]
    // A factor kept as a Float reads 90% as 0.8999999761581421, so steps compare with this slack.
    private static let slack = 0.001

    public static func next(after factor: Double) -> Double? { all.first { $0 > factor + slack } }
    public static func previous(before factor: Double) -> Double? { all.last { $0 < factor - slack } }

    public static func percent(_ factor: Double) -> Int? {
        abs(factor - 1) < slack ? nil : Int((factor * 100).rounded())
    }
}
