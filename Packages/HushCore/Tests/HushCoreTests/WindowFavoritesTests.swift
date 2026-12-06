import Testing
import HushCore

@Suite struct WindowFavoritesTests {
    @Test func aFirstLaunchLinesTheTilesUpInSpaceOrder() {
        #expect(WindowFavorites.arranged(bySpace: [["g1", "g2"], [], ["u1"]], saved: []) == ["g1", "g2", "u1"])
    }

    @Test func theSavedOrderComesFirstAndNewTilesFollowInSpaceOrder() {
        let order = WindowFavorites.arranged(bySpace: [["g1", "g2", "g3"], ["u1", "u2"]], saved: ["u2", "g2", "g1"])
        #expect(order == ["u2", "g2", "g1", "g3", "u1"])
    }

    @Test func idsThatAreNoLongerFavoritesDropOut() {
        #expect(WindowFavorites.arranged(bySpace: [["g1"], ["u1"]], saved: ["gone", "u1", "g1", "old"]) == ["u1", "g1"])
        #expect(WindowFavorites.arranged(bySpace: [[], []], saved: ["gone"]) == [])
    }

    @Test func anIdListsOnce() {
        #expect(WindowFavorites.arranged(bySpace: [["a", "b"], ["b"]], saved: ["b", "a", "b"]) == ["b", "a"])
    }

    @Test func aMoveCountsItsIndexAfterTheTileLeaves() {
        #expect(WindowFavorites.placing("a", at: 2, in: ["a", "b", "c"]) == ["b", "c", "a"])
        #expect(WindowFavorites.placing("c", at: 0, in: ["a", "b", "c"]) == ["c", "a", "b"])
        #expect(WindowFavorites.placing("b", at: 1, in: ["a", "b", "c"]) == ["a", "b", "c"])
    }

    @Test func aNewTileLandsAtItsIndexAndAnIndexPastTheEndsClamps() {
        #expect(WindowFavorites.placing("n", at: 1, in: ["a", "b"]) == ["a", "n", "b"])
        #expect(WindowFavorites.placing("n", at: 9, in: ["a", "b"]) == ["a", "b", "n"])
        #expect(WindowFavorites.placing("a", at: -3, in: ["b", "a"]) == ["a", "b"])
        #expect(WindowFavorites.placing("n", at: 0, in: []) == ["n"])
    }

    @Test func aTilesPlaceInItsOwnSpaceCountsOnlyThatSpacesTilesBeforeIt() {
        let order = ["u1", "g1", "u2", "g2", "g3"]
        #expect(WindowFavorites.place(of: "g2", in: order, among: ["g1", "g2", "g3"]) == 1)
        #expect(WindowFavorites.place(of: "u1", in: order, among: ["u1", "u2"]) == 0)
        #expect(WindowFavorites.place(of: "g3", in: order, among: ["g1", "g2", "g3"]) == 2)
        #expect(WindowFavorites.place(of: "gone", in: order, among: ["g1"]) == 1)
    }

    @Test func theKeysWalkTheGivenOrderAndWrap() {
        let all = ["t1", "t2", "r1"]
        #expect(WindowFavorites.step(from: "t2", by: 1, in: all) == "r1")
        #expect(WindowFavorites.step(from: "r1", by: 1, in: all) == "t1")
        #expect(WindowFavorites.step(from: "t1", by: -1, in: all) == "r1")
        #expect(WindowFavorites.step(from: nil, by: 1, in: all) == "t1")
        #expect(WindowFavorites.step(from: "gone", by: -1, in: all) == "t1")
        #expect(WindowFavorites.step(from: "t1", by: 1, in: []) == nil)
    }
}
