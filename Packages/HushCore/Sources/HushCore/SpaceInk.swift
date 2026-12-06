import Foundation

// What a mark is drawn in on a fill of a Space's color, like the check on a color swatch.
public enum SpaceInk: String, Sendable {
    case light
    case dark

    // WCAG's relative luminance, from sRGB parts between 0 and 1.
    public static func luminance(red: Double, green: Double, blue: Double) -> Double {
        func linear(_ part: Double) -> Double { part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    // WCAG asks 3 to 1 for a graphic, so white stays on every color that gives it that much and a paler color takes the dark ink.
    public static func on(red: Double, green: Double, blue: Double) -> SpaceInk {
        1.05 / (luminance(red: red, green: green, blue: blue) + 0.05) >= 3 ? .light : .dark
    }

    // Black has no contrast with a dark sidebar, so a color that dark draws its dot pale there.
    public static func palesMarks(red: Double, green: Double, blue: Double, darkSidebar: Bool) -> Bool {
        darkSidebar && luminance(red: red, green: green, blue: blue) < 0.02
    }

    // An emoji brings its own colors, so only a letter, digit or sign takes the ink.
    public static func takesInk(_ text: String) -> Bool {
        !text.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }
    }
}
