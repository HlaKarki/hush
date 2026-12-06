import Testing
import HushCore

@Suite struct SpaceInkTests {
    private func ink(_ hex: UInt32) -> SpaceInk {
        SpaceInk.on(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }

    @Test func luminanceFollowsTheSRGBCurve() {
        #expect(SpaceInk.luminance(red: 0, green: 0, blue: 0) == 0)
        #expect(abs(SpaceInk.luminance(red: 1, green: 1, blue: 1) - 1) < 0.0001)
        #expect(abs(SpaceInk.luminance(red: 128.0 / 255, green: 128.0 / 255, blue: 128.0 / 255) - 0.2159) < 0.0005)
        #expect(abs(SpaceInk.luminance(red: 1, green: 0, blue: 0) - 0.2126) < 0.0001)
    }

    @Test func whiteStaysOnTheColorsThatGiveItThreeToOne() {
        // Blue, Purple, Pink, Red and Gray from the Space palette.
        for hex in [0x6B7DD9, 0x8F6BF0, 0xE0609E, 0xD9383D, 0x8A8F98] as [UInt32] { #expect(ink(hex) == .light) }
        #expect(ink(0x000000) == .light)
    }

    @Test func aPaleColorTakesTheDarkInk() {
        // Orange, Yellow, Green and Teal from the Space palette.
        for hex in [0xE8853A, 0xD6A82B, 0x40B380, 0x34A8B5] as [UInt32] { #expect(ink(hex) == .dark) }
        #expect(ink(0xFFFFFF) == .dark)
    }

    @Test func aLetterTakesInkAndAnEmojiKeepsItsOwnColors() {
        for text in ["A", "z", "7", "#", "é", "字"] { #expect(SpaceInk.takesInk(text)) }
        for text in ["🎨", "❤️", "🇺🇸", "🎓"] { #expect(!SpaceInk.takesInk(text)) }
    }

    @Test func aColorTooDarkForADarkSidebarDrawsItsMarksPale() {
        #expect(SpaceInk.palesMarks(red: 0, green: 0, blue: 0, darkSidebar: true))
        #expect(SpaceInk.palesMarks(red: 0.11, green: 0.11, blue: 0.12, darkSidebar: true))
        #expect(!SpaceInk.palesMarks(red: 0, green: 0, blue: 0, darkSidebar: false))
        // A dark navy still reads as a color, and Gray is the darkest of the palette's other colors.
        #expect(!SpaceInk.palesMarks(red: 0x1A / 255.0, green: 0x23 / 255.0, blue: 0x7E / 255.0, darkSidebar: true))
        #expect(!SpaceInk.palesMarks(red: 0x8A / 255.0, green: 0x8F / 255.0, blue: 0x98 / 255.0, darkSidebar: true))
    }
}
