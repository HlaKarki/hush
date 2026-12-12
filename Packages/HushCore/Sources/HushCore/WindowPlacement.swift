import CoreGraphics

// The main window's frame as tabs.json keeps it.
public struct WindowFrame: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(_ rect: CGRect) {
        x = rect.minX
        y = rect.minY
        width = rect.width
        height = rect.height
    }

    public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

public enum WindowPlacement {
    // The display a frame was saved on can be gone or smaller by the next launch, so the frame lands fully on a screen.
    // screens are visible frames with the main screen first.
    public static func frame(saved: CGRect, screens: [CGRect], minimum: CGSize) -> CGRect? {
        guard let main = screens.first else { return nil }
        func overlap(_ screen: CGRect) -> CGFloat {
            let shared = saved.intersection(screen)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        let best = screens.max { overlap($0) < overlap($1) } ?? main
        let onScreen = overlap(best) > 0
        let screen = onScreen ? best : main
        let width = max(min(saved.width, screen.width), minimum.width)
        let height = max(min(saved.height, screen.height), minimum.height)
        guard onScreen else {
            return CGRect(x: (screen.midX - width / 2).rounded(.down), y: (screen.midY - height / 2).rounded(.down),
                          width: width, height: height)
        }
        let x = max(min(saved.minX, screen.maxX - width), screen.minX)
        let y = max(min(saved.minY, screen.maxY - height), screen.minY)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    // A window of the same kind already at the saved place makes the new one step down and right, so the first still shows.
    public static func opening(saved: CGRect, taken: [CGRect], screens: [CGRect], minimum: CGSize) -> CGRect? {
        var candidate = saved
        var placed = frame(saved: candidate, screens: screens, minimum: minimum)
        for _ in 0..<16 {
            guard let current = placed, taken.contains(where: { abs($0.minX - current.minX) < 1 && abs($0.minY - current.minY) < 1 }) else { break }
            candidate = CGRect(x: current.minX + 24, y: current.minY - 24, width: current.width, height: current.height)
            placed = frame(saved: candidate, screens: screens, minimum: minimum)
        }
        return placed
    }
}
