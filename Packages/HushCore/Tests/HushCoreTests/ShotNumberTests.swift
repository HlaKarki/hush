import Testing
import HushCore

@Suite struct ShotNumberTests {
    @Test func theNextShotFollowsTheHighestNumber() {
        #expect(ShotNumber.next(after: []) == 1)
        #expect(ShotNumber.next(after: ["1.png", "2.png", "3.png"]) == 4)
        #expect(ShotNumber.next(after: ["10.jpg", "9.png", "2.PNG"]) == 11)
        #expect(ShotNumber.next(after: ["2.png", "10.PNG", "007.JPG"]) == 11)
        #expect(ShotNumber.next(after: ["2.png", "007.png"]) == 8)
    }

    @Test func aFileThatIsNoNumberedPictureCountsForNothing() {
        #expect(ShotNumber.next(after: ["2.png", "frame-webkit-7.jpg", "webkit-3-8.png", "7-last.png", "9.txt", "9", "9.png.tmp", ".png"]) == 3)
        #expect(ShotNumber.next(after: ["0.png", "-4.png", "+5.png", "6.5.png", "٧.png", "8.jpeg"]) == 1)
    }

    @Test func aNumberTooBigToCountOnFromIsPassedOver() {
        #expect(ShotNumber.next(after: ["3.png", "\(Int.max).png", "99999999999999999999.png"]) == 4)
        #expect(ShotNumber.next(after: ["3.png", "999999999.png"]) == 1_000_000_000)
        #expect(ShotNumber.next(after: ["3.png", "1000000000.png"]) == 4)
    }
}
