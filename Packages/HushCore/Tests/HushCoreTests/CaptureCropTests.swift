import Foundation
import Testing
import HushCore

@Suite struct CaptureCropTests {
    private let view = CGSize(width: 800, height: 600)

    @Test func aRectInPointsLandsOnTheShotsPixels() {
        let rect = CGRect(x: 40, y: 40, width: 200, height: 100)
        #expect(CaptureCrop.pixels(rect: rect, view: view, image: CGSize(width: 1600, height: 1200))
            == CGRect(x: 80, y: 80, width: 400, height: 200))
        #expect(CaptureCrop.pixels(rect: rect, view: view, image: view) == rect)
    }

    @Test func aRectPastTheViewIsCutToIt() {
        #expect(CaptureCrop.pixels(rect: CGRect(x: 700, y: 500, width: -800, height: -600), view: view, image: view)
            == CGRect(x: 0, y: 0, width: 700, height: 500))
        #expect(CaptureCrop.pixels(rect: CGRect(x: 750, y: 550, width: 100, height: 100), view: view, image: CGSize(width: 1600, height: 1200))
            == CGRect(x: 1500, y: 1100, width: 100, height: 100))
    }

    @Test func fractionalPointsGrowToWholePixels() {
        #expect(CaptureCrop.pixels(rect: CGRect(x: 10.25, y: 10.25, width: 20.5, height: 20.5), view: view, image: CGSize(width: 1600, height: 1200))
            == CGRect(x: 20, y: 20, width: 42, height: 42))
    }

    @Test func nothingLeftGivesNil() {
        #expect(CaptureCrop.pixels(rect: CGRect(x: 900, y: 0, width: 50, height: 50), view: view, image: view) == nil)
        #expect(CaptureCrop.pixels(rect: CGRect(x: 10, y: 10, width: 0.2, height: 50), view: view, image: CGSize(width: 1600, height: 1200)) == nil)
        #expect(CaptureCrop.pixels(rect: CGRect(x: 10, y: 10, width: 50, height: 50), view: .zero, image: view) == nil)
    }

    @Test func theNameHasTheSiteAndA24HourTime() throws {
        let date = try #require(ISO8601DateFormatter().date(from: "2026-11-11T18:02:03Z"))
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        #expect(CaptureCrop.name(site: "example.com", at: date, in: zone) == "example.com capture 2026-11-11 at 13.02.03.png")
    }
}
