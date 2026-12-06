import Foundation
import Testing
import HushCore

@Suite struct ExtensionSettingsTests {
    private let saving = "services.passwordSavingEnabled"

    @Test func aSettingNobodySetIsOnAndEveryExtensionMayTakeIt() {
        let settings = ExtensionSettings()
        #expect(settings.get(saving, for: "bitwarden") == (true, .controllable))
    }

    @Test func theLastExtensionToSetASettingControlsItAndTheOthersReadItsValue() {
        var settings = ExtensionSettings()
        let first = settings.set(saving, to: false, by: "bitwarden")
        #expect(first)
        #expect(settings.get(saving, for: "bitwarden") == (false, .controlled))
        #expect(settings.get(saving, for: "other") == (false, .byOthers))
        let again = settings.set(saving, to: false, by: "bitwarden")
        let other = settings.set(saving, to: true, by: "other")
        #expect(!again && other)
        #expect(settings.get(saving, for: "bitwarden") == (true, .byOthers))
    }

    @Test func aClearHandsTheSettingBackToTheExtensionBeforeOrToItsDefault() {
        var settings = ExtensionSettings()
        settings.set(saving, to: false, by: "bitwarden")
        settings.set(saving, to: true, by: "other")
        let otherGone = settings.clear(saving, by: "other")
        #expect(otherGone)
        #expect(settings.get(saving, for: "bitwarden") == (false, .controlled))
        let bitwardenGone = settings.clear(saving, by: "bitwarden")
        let none = settings.clear(saving, by: "bitwarden")
        #expect(bitwardenGone && !none)
        #expect(settings.get(saving, for: "bitwarden") == (true, .controllable))
    }

    @Test func anExtensionThatGoesGivesUpEverySettingItHeldAndSaysWhichChanged() {
        var settings = ExtensionSettings()
        settings.set(saving, to: false, by: "bitwarden")
        settings.set("services.autofillAddressEnabled", to: true, by: "bitwarden")
        let changed = settings.remove("bitwarden")
        #expect(changed == [saving])
        #expect(settings.value(saving))
        #expect(settings == ExtensionSettings())
    }

    @Test func theSettingsSurviveASave() throws {
        var settings = ExtensionSettings()
        settings.set(saving, to: false, by: "bitwarden")
        let back = try JSONDecoder().decode(ExtensionSettings.self, from: JSONEncoder().encode(settings))
        #expect(back == settings)
        #expect(back.get(saving, for: "bitwarden") == (false, .controlled))
    }
}
