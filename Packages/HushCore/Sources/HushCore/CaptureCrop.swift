import CoreGraphics
import Foundation

// Capture shoots the whole viewport, so a rect picked in the page's view points maps onto the shot's pixels.
public enum CaptureCrop {
    public static func pixels(rect: CGRect, view: CGSize, image: CGSize) -> CGRect? {
        guard view.width > 0, view.height > 0 else { return nil }
        let cut = rect.standardized.intersection(CGRect(origin: .zero, size: view))
        guard !cut.isNull else { return nil }
        let sx = image.width / view.width, sy = image.height / view.height
        guard cut.width * sx >= 1, cut.height * sy >= 1 else { return nil }
        return CGRect(x: cut.minX * sx, y: cut.minY * sy, width: cut.width * sx, height: cut.height * sy).integral
            .intersection(CGRect(origin: .zero, size: image))
    }

    // A 24-hour clock keeps AM and PM out of the name, since macOS puts a narrow space before them that breaks pasted paths.
    public static func name(site: String, at date: Date, in zone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "\(site) capture \(format.string(from: date)).png"
    }
}
