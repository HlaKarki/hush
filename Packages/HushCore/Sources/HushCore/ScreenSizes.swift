import Foundation

public struct ScreenDevice: Equatable, Sendable {
    public let name: String
    public let size: ScreenSize
}

public enum ScreenSizeItem: Equatable, Sendable {
    case device(ScreenDevice)
    case saved(ScreenSize)
    case save
    case remove
    case fill
}

public enum ScreenSizes {
    public static let devices = [
        ScreenDevice(name: "Phone", size: ScreenSize(width: 390, height: 844)),
        ScreenDevice(name: "Small phone", size: ScreenSize(width: 375, height: 667)),
        ScreenDevice(name: "Tablet", size: ScreenSize(width: 820, height: 1180)),
        ScreenDevice(name: "Laptop", size: ScreenSize(width: 1280, height: 800)),
        ScreenDevice(name: "Desktop", size: ScreenSize(width: 1440, height: 900)),
    ]

    public static let phoneAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"

    public static func device(for size: ScreenSize) -> ScreenDevice? { devices.first { $0.size == size } }

    public static func items(saved: [ScreenSize], current: ScreenSize? = nil) -> [ScreenSizeItem] {
        var items = devices.map(ScreenSizeItem.device) + saved.map(ScreenSizeItem.saved)
        items.append(current.map(saved.contains) == true ? .remove : .save)
        items.append(.fill)
        return items
    }
}

// The sizes a person saved, shared by every site and Space.
public struct ScreenSizesFile: Codable, Equatable, Sendable {
    public var sizes: [ScreenSize]

    public init(sizes: [ScreenSize] = []) {
        self.sizes = sizes
    }

    // A hand edit can leave out the list or write a size that is no size, so those read as nothing.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let loose = try values.decodeIfPresent([Loose].self, forKey: .sizes) ?? []
        var kept: [ScreenSize] = []
        for size in loose.compactMap(\.size) where size.width > 0 && size.height > 0 {
            let next = ScreenFit.clamped(size)
            if !kept.contains(next), ScreenSizes.device(for: next) == nil { kept.append(next) }
        }
        sizes = kept
    }

    public func saving(_ size: ScreenSize) -> ScreenSizesFile {
        let size = ScreenFit.clamped(size)
        guard !sizes.contains(size), ScreenSizes.device(for: size) == nil else { return self }
        return ScreenSizesFile(sizes: sizes + [size])
    }

    public func removing(_ size: ScreenSize) -> ScreenSizesFile {
        ScreenSizesFile(sizes: sizes.filter { $0 != size })
    }

    private struct Loose: Decodable {
        let size: ScreenSize?
        init(from decoder: Decoder) throws { size = try? ScreenSize(from: decoder) }
    }
}
