import Testing
import HushCore

@Suite struct MediaTimeTests {
    @Test func labelsReadMinutesAndSecondsAndAddHoursFromOneHour() {
        #expect(MediaTime.label(0) == "0:00")
        #expect(MediaTime.label(5.4) == "0:05")
        #expect(MediaTime.label(65) == "1:05")
        #expect(MediaTime.label(3605) == "1:00:05")
    }

    @Test func aNegativeOrUnknownTimeReadsAsZero() {
        #expect(MediaTime.label(-3) == "0:00")
        #expect(MediaTime.label(.nan) == "0:00")
        #expect(MediaTime.label(.infinity) == "0:00")
    }
}
