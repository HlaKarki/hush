import Testing
import HushCore

@Suite struct SpaceIconTests {
    @Test func theShownSpacesIconIsBrightAndTheOthersDim() {
        let icon = SpaceIcon.shown("school")
        #expect(icon.strength(shown: true, hovered: false) == 0.9)
        #expect(icon.strength(shown: true, hovered: true) == 0.9)
        #expect(icon.strength(shown: false, hovered: true) == 0.6)
        #expect(icon.strength(shown: false, hovered: false) == 0.35)
        #expect(SpaceIcon.shown("V").strength(shown: false, hovered: false) == 0.35)
        #expect(SpaceIcon.shown("V").strength(shown: true, hovered: false) == 0.9)
    }

    @Test func anEmojiAndADotKeepMoreOfTheirOwnColorAtRest() {
        #expect(SpaceIcon.shown("🎓").strength(shown: true, hovered: false) == 1)
        #expect(SpaceIcon.shown("🎓").strength(shown: false, hovered: true) == 0.8)
        #expect(SpaceIcon.shown("🎓").strength(shown: false, hovered: false) == 0.5)
        #expect(SpaceIcon.dot.strength(shown: true, hovered: false) == 1)
        #expect(SpaceIcon.dot.strength(shown: false, hovered: true) == 0.8)
        #expect(SpaceIcon.dot.strength(shown: false, hovered: false) == 0.55)
    }

    @Test func theGridHoldsFortyIconsWithNamesNoLetterCanBe() {
        #expect(SpaceIcon.glyphs.count == 40)
        #expect(SpaceIcon.glyphs.count % SpaceIcon.columns == 0)
        #expect(Set(SpaceIcon.glyphs.map(\.id)).count == 40)
        #expect(Set(SpaceIcon.glyphs.map(\.symbol)).count == 40)
        #expect(SpaceIcon.glyphs.allSatisfy { $0.id.count > 1 && $0.id == $0.id.lowercased() })
        #expect(SpaceIcon.glyphs.prefix(3).map(\.id) == ["home", "work", "school"])
        #expect(SpaceIcon.glyphs[3].label == "Book")
    }

    @Test func anIconsNameSavesAsThatIcon() {
        #expect(SpaceIcon.stored("book") == "book")
        #expect(SpaceIcon.stored("  Book \n") == "book")
        #expect(SpaceIcon.stored("MUSIC") == "music")
    }

    @Test func otherTextKeepsItsFirstCharacter() {
        #expect(SpaceIcon.stored("🎓") == "🎓")
        #expect(SpaceIcon.stored("U") == "U")
        #expect(SpaceIcon.stored("hello") == "h")
        #expect(SpaceIcon.stored("books") == "b")
        #expect(SpaceIcon.stored(" 👩‍💻 dev") == "👩‍💻")
    }

    @Test func nothingTypedBringsBackTheDot() {
        #expect(SpaceIcon.stored(nil) == nil)
        #expect(SpaceIcon.stored("") == nil)
        #expect(SpaceIcon.stored("  \n") == nil)
    }

    @Test func aSavedValueShowsAsTheDotTextOrAnIcon() {
        #expect(SpaceIcon.shown(nil) == .dot)
        #expect(SpaceIcon.shown("") == .dot)
        #expect(SpaceIcon.shown("🎓") == .text("🎓"))
        #expect(SpaceIcon.shown("U") == .text("U"))
        #expect(SpaceIcon.shown("school") == .glyph(SpaceIcon.Glyph(id: "school", symbol: "graduationcap")))
    }

    @Test func aHandEditedValueThatNamesNoIconShowsItsFirstCharacter() {
        #expect(SpaceIcon.shown("unicorn") == .text("u"))
        #expect(SpaceIcon.shown("School") == .text("S"))
    }

    @Test func theToolsTakeOneCharacterOrAnIconsName() {
        #expect(SpaceIcon.fits(""))
        #expect(SpaceIcon.fits("📚"))
        #expect(SpaceIcon.fits(" U "))
        #expect(SpaceIcon.fits("book"))
        #expect(SpaceIcon.fits("Book"))
        #expect(!SpaceIcon.fits("books"))
        #expect(!SpaceIcon.fits("📚 Reading"))
    }

    @Test func downFromTheFieldStartsAtTheCurrentIconOrTheFirst() {
        #expect(SpaceIcon.step(from: nil, dx: 0, dy: 1, picked: nil) == 0)
        #expect(SpaceIcon.step(from: nil, dx: 0, dy: 1, picked: "school") == 2)
        #expect(SpaceIcon.step(from: nil, dx: 0, dy: 1, picked: "🎓") == 0)
        #expect(SpaceIcon.step(from: nil, dx: 1, dy: 0, picked: nil) == nil)
        #expect(SpaceIcon.step(from: nil, dx: 0, dy: -1, picked: nil) == nil)
    }

    @Test func theArrowsMoveInsideTheGridAndStopAtItsEdges() {
        #expect(SpaceIcon.step(from: 0, dx: 1, dy: 0, picked: nil) == 1)
        #expect(SpaceIcon.step(from: 0, dx: -1, dy: 0, picked: nil) == 0)
        #expect(SpaceIcon.step(from: 9, dx: 1, dy: 0, picked: nil) == 9)
        #expect(SpaceIcon.step(from: 4, dx: 0, dy: 1, picked: nil) == 14)
        #expect(SpaceIcon.step(from: 34, dx: 0, dy: 1, picked: nil) == 34)
        #expect(SpaceIcon.step(from: 39, dx: 1, dy: 0, picked: nil) == 39)
        #expect(SpaceIcon.step(from: 14, dx: 0, dy: -1, picked: nil) == 4)
    }

    @Test func upFromTheTopRowGoesBackToTheField() {
        #expect(SpaceIcon.step(from: 4, dx: 0, dy: -1, picked: nil) == nil)
        #expect(SpaceIcon.step(from: 0, dx: 0, dy: -1, picked: "moon") == nil)
    }
}
