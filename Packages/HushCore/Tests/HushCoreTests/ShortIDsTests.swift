import Testing
import HushCore

@Suite struct ShortIDsTests {
    @Test func eachIDShortensToSixLowercaseCharacters() {
        let ids = ["3FA2C1D0-9B07-4E11-8C2A-0D5E6F7A8B9C", "9B07DE11-0000-4000-8000-000000000000"]
        #expect(ShortIDs.make(ids) == [ids[0]: "3fa2c1", ids[1]: "9b07de"])
    }

    @Test func twoIDsSharingTheirStartGrowUntilTheyDiffer() {
        let ids = ["ABCDEF12-0000", "ABCDEF19-0000", "ABCDE000-0000"]
        #expect(ShortIDs.make(ids) == [ids[0]: "abcdef12", ids[1]: "abcdef19", ids[2]: "abcde0"])
    }

    @Test func aPrefixOfFourOrMoreInAnyCaseFindsOneID() {
        let ids = ["3FA2C1D0-9B07", "3FB00000-0000", "9B07DE11-0000"]
        #expect(ShortIDs.match("3fa2", in: ids) == .one(ids[0]))
        #expect(ShortIDs.match(" [3FA2C1] ", in: ids) == .one(ids[0]))
        #expect(ShortIDs.match("3fa2c1d09b07", in: ids) == .one(ids[0]))
        #expect(ShortIDs.match("3fa2c1d0-9b07", in: ids) == .one(ids[0]))
    }

    @Test func aSharedOrShortOrUnknownPrefixFindsNothing() {
        let ids = ["3FA2C1D0-9B07", "3FA2C1FF-0000"]
        #expect(ShortIDs.match("3fa2c1", in: ids) == .ambiguous)
        #expect(ShortIDs.match("3fa", in: ids) == .unknown)
        #expect(ShortIDs.match("ffff", in: ids) == .unknown)
    }
}
