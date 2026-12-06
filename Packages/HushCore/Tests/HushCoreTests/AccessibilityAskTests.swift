import Testing
import HushCore

@Suite struct AccessibilityAskTests {
    @Test func eitherAttributeTurnsTheTreeOnAndBothMustGoForItToTurnOff() {
        var ask = AccessibilityAsk()
        #expect(ask.set("AXManualAccessibility", true) == true)
        #expect(ask.set("AXEnhancedUserInterface", true) == nil)
        #expect(ask.set("AXEnhancedUserInterface", false) == nil)
        #expect(ask.set("AXManualAccessibility", true) == nil)
        #expect(ask.set("AXManualAccessibility", false) == false)
        #expect(ask.set("AXEnhancedUserInterface", true) == true)
        #expect(ask.set("AXEnhancedUserInterface", false) == false)
    }

    @Test func otherAttributesAndRepeatsChangeNothing() {
        var ask = AccessibilityAsk()
        #expect(ask.set("AXEnhancedUserInterface", false) == nil)
        #expect(ask.set("AXFrontmost", true) == nil)
        #expect(ask.on == false)
    }
}
