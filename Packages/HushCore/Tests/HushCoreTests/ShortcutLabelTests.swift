import Testing
import HushCore

@Suite struct ShortcutLabelTests {
    @Test func modifiersComeInApplesOrderBeforeTheKey() {
        #expect(ShortcutLabel.text(key: "i", control: false, option: true, shift: false, command: true) == "⌥⌘I")
        #expect(ShortcutLabel.text(key: "=", control: true, option: false, shift: true, command: false) == "⌃⇧=")
        #expect(ShortcutLabel.text(key: ",", control: false, option: false, shift: false, command: true) == "⌘,")
    }

    @Test func anUppercaseLetterMeansShift() {
        #expect(ShortcutLabel.text(key: "C", control: false, option: false, shift: false, command: true) == "⇧⌘C")
        #expect(ShortcutLabel.text(key: "V", control: false, option: true, shift: true, command: true) == "⌥⇧⌘V")
    }

    @Test func keysWithoutAPrintableFaceGetTheirSymbols() {
        #expect(ShortcutLabel.text(key: "\u{f701}", control: false, option: true, shift: false, command: true) == "⌥⌘↓")
        #expect(ShortcutLabel.text(key: "\u{f702}", control: false, option: true, shift: false, command: true) == "⌥⌘←")
        #expect(ShortcutLabel.text(key: "\t", control: true, option: false, shift: true, command: false) == "⌃⇧⇥")
        #expect(ShortcutLabel.text(key: "\u{8}", control: false, option: false, shift: true, command: true) == "⇧⌘⌫")
        #expect(ShortcutLabel.text(key: "\r", control: false, option: false, shift: false, command: true) == "⌘↩")
    }

    @Test func theFnKeyComesFirst() {
        #expect(ShortcutLabel.text(key: "f", function: true, control: true, option: false, shift: false, command: false) == "fn ⌃F")
        #expect(ShortcutLabel.text(key: "e", function: true, control: false, option: false, shift: false, command: false) == "fn E")
    }

    @Test func anItemWithNoKeyHasNoLabel() {
        #expect(ShortcutLabel.text(key: "", control: false, option: false, shift: false, command: true) == "")
    }
}
