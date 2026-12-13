import CoreGraphics
import Foundation

public struct ScreenSize: Codable, Equatable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var rotated: ScreenSize { ScreenSize(width: height, height: width) }
}

public enum ScreenFitChoice: Equatable, Sendable {
    case fit, actual
}

public struct ScreenMode: Equatable, Sendable {
    public var size: ScreenSize
    public var choice: ScreenFitChoice
    public var phoneAgent: Bool

    public init(size: ScreenSize, choice: ScreenFitChoice = .fit, phoneAgent: Bool = false) {
        self.size = size
        self.choice = choice
        self.phoneAgent = phoneAgent
    }
}

// The frame sits in the room with its top left at the room's origin, so a frame that fills a side of the room starts at 0 there.
public struct ScreenLayout: Equatable, Sendable {
    public var frame: CGRect
    public var zoom: Double
    public var percent: Int
    public var scrolls: Bool

    public init(frame: CGRect, zoom: Double, percent: Int, scrolls: Bool) {
        self.frame = frame
        self.zoom = zoom
        self.percent = percent
        self.scrolls = scrolls
    }
}

public enum ScreenEdge: Equatable, Sendable {
    case right, bottom, corner
}

// The page is laid out at its picked size and shrunk to fit, which is the view's zoom, so the page still reads the true width.
public enum ScreenFit {
    public static let barHeight: CGFloat = 36
    public static let margin: CGFloat = 12
    public static let minimumZoom = 0.25
    public static let widths = 240...3840
    public static let heights = 240...2400

    public static func layout(_ mode: ScreenMode, room: CGSize) -> ScreenLayout? {
        guard room.width > 0, room.height > 0 else { return nil }
        let wide = Double(mode.size.width)
        let high = Double(mode.size.height)
        let zoom: Double
        switch mode.choice {
        case .actual: zoom = 1
        case .fit: zoom = max(min(room.width / wide, room.height / high, 1), minimumZoom)
        }
        let size = CGSize(width: wide * zoom, height: high * zoom)
        let slack = 0.001
        let overflowsX = size.width > room.width + slack
        let overflowsY = size.height > room.height + slack
        let origin = CGPoint(x: overflowsX ? 0 : (room.width - size.width) / 2, y: overflowsY ? 0 : (room.height - size.height) / 2)
        return ScreenLayout(frame: CGRect(origin: origin, size: size), zoom: zoom, percent: Int((zoom * 100).rounded()),
                            scrolls: overflowsX || overflowsY)
    }

    // WebKit floors the view to whole points before it lays out, so a shrunk frame takes whole points and a zoom a hair under, and the page sees the picked width.
    public static func snapped(_ layout: ScreenLayout, size: ScreenSize, scale: Double) -> ScreenLayout {
        guard scale > 0, layout.zoom < 1 else { return layout }
        let wide = (Double(size.width) * layout.zoom * scale).rounded(.down) / scale
        let zoom = wide / (Double(size.width) + 0.001)
        let high = (Double(size.height) * zoom * scale).rounded(.up) / scale
        let frame = CGRect(x: (layout.frame.minX * scale).rounded() / scale, y: (layout.frame.minY * scale).rounded() / scale, width: wide, height: high)
        return ScreenLayout(frame: frame, zoom: zoom, percent: Int((zoom * 100).rounded()), scrolls: layout.scrolls)
    }

    public static func typed(_ text: String, height: Bool = false) -> Int? {
        guard let value = Double(text.trimmingCharacters(in: .whitespaces)), value.isFinite else { return nil }
        let range = height ? heights : widths
        return min(max(Int(value.rounded()), range.lowerBound), range.upperBound)
    }

    // The pointer moves in the frame's own flipped coordinates, so down is positive and grows the height.
    public static func dragged(_ size: ScreenSize, edge: ScreenEdge, by move: CGSize, zoom: Double) -> ScreenSize {
        let scale = max(zoom, minimumZoom)
        var next = size
        if edge != .bottom { next.width = clamped(Double(size.width) + move.width / scale, widths) }
        if edge != .right { next.height = clamped(Double(size.height) + move.height / scale, heights) }
        return next
    }

    public static func clamped(_ size: ScreenSize) -> ScreenSize {
        ScreenSize(width: clamped(Double(size.width), widths), height: clamped(Double(size.height), heights))
    }

    private static func clamped(_ value: Double, _ range: ClosedRange<Int>) -> Int {
        min(max(Int(value.rounded()), range.lowerBound), range.upperBound)
    }
}
