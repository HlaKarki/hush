import CoreGraphics
import Foundation
import Testing
import HushCore

@Suite struct ScreenSizeTests {
    private static let room = CGSize(width: 1000, height: 740)
    private static let phone = ScreenSize(width: 390, height: 844)

    private func layout(_ width: Int, _ height: Int, _ choice: ScreenFitChoice = .fit, in room: CGSize = room) -> ScreenLayout? {
        ScreenFit.layout(ScreenMode(size: ScreenSize(width: width, height: height), choice: choice), room: room)
    }

    @Test func phoneFitsByHeight() throws {
        let shown = try #require(layout(390, 844))
        let zoom = 740.0 / 844
        #expect(shown.zoom == zoom)
        #expect(shown.percent == 88)
        #expect(shown.frame.size == CGSize(width: 390 * zoom, height: 740))
        #expect(shown.frame.origin == CGPoint(x: (1000 - 390 * zoom) / 2, y: 0))
        #expect(!shown.scrolls)
    }

    @Test func laptopFitsByWidth() throws {
        let shown = try #require(layout(1280, 800))
        #expect(shown.zoom == 0.78125)
        #expect(shown.percent == 78)
        #expect(shown.frame.size == CGSize(width: 1000, height: 625))
        #expect(shown.frame.origin == CGPoint(x: 0, y: 57.5))
        #expect(!shown.scrolls)
    }

    @Test func snappedFrameLaysTheWidthOutExactly() throws {
        let size = ScreenSize(width: 820, height: 1180)
        let fitted = try #require(layout(820, 1180))
        let snapped = ScreenFit.snapped(fitted, size: size)
        #expect(Int((snapped.frame.width / snapped.zoom).rounded(.down)) == 820)
        #expect(Int((snapped.frame.height / snapped.zoom).rounded(.down)) >= 1180)
        #expect(snapped.frame.width == snapped.frame.width.rounded())
        #expect(snapped.frame.width <= fitted.frame.width)
        #expect(snapped.frame.origin == CGPoint(x: fitted.frame.minX.rounded(), y: fitted.frame.minY.rounded()))
        #expect(snapped.percent == Int((snapped.zoom * 100).rounded()))
        #expect(snapped.scrolls == fitted.scrolls)
        #expect(ScreenFit.snapped(try #require(layout(375, 667)), size: ScreenSize(width: 375, height: 667)).zoom == 1)
    }

    @Test func smallPhoneShowsAt100() throws {
        let shown = try #require(layout(375, 667))
        #expect(shown.zoom == 1)
        #expect(shown.percent == 100)
        #expect(shown.frame == CGRect(x: 312.5, y: 36.5, width: 375, height: 667))
    }

    @Test func actualScrolls() throws {
        let shown = try #require(layout(1440, 900, .actual))
        #expect(shown.zoom == 1)
        #expect(shown.frame == CGRect(x: 0, y: 0, width: 1440, height: 900))
        #expect(shown.scrolls)
    }

    @Test func actualCentresAFrameThatFits() throws {
        let shown = try #require(layout(390, 844, .actual, in: CGSize(width: 1000, height: 1000)))
        #expect(shown.frame == CGRect(x: 305, y: 78, width: 390, height: 844))
        #expect(!shown.scrolls)
    }

    @Test func fitStopsAtMinimum() throws {
        let shown = try #require(layout(1440, 900, in: CGSize(width: 200, height: 200)))
        #expect(shown.zoom == 0.25)
        #expect(shown.percent == 25)
        #expect(shown.frame.size == CGSize(width: 360, height: 225))
        #expect(shown.frame.origin == CGPoint(x: 0, y: 0))
        #expect(shown.scrolls)
    }

    @Test func overflowOnOneAxisKeepsThatOriginAtZero() throws {
        let wide = try #require(layout(1440, 300, .actual, in: CGSize(width: 1000, height: 740)))
        #expect(wide.frame.origin == CGPoint(x: 0, y: 220))
        #expect(wide.scrolls)
        let tall = try #require(layout(300, 1200, .actual, in: CGSize(width: 1000, height: 740)))
        #expect(tall.frame.origin == CGPoint(x: 350, y: 0))
        #expect(tall.scrolls)
    }

    @Test func emptyRoom() {
        #expect(layout(390, 844, in: CGSize(width: 0, height: 740)) == nil)
        #expect(layout(390, 844, in: CGSize(width: 1000, height: 0)) == nil)
    }

    @Test func typedClamps() {
        #expect(ScreenFit.typed("100") == 240)
        #expect(ScreenFit.typed("5000") == 3840)
        #expect(ScreenFit.typed("5000", height: true) == 2400)
        #expect(ScreenFit.typed(" 500 ") == 500)
        #expect(ScreenFit.typed("abc") == nil)
        #expect(ScreenFit.typed("") == nil)
    }

    @Test func typedClampsHugeNumbersBeforeConverting() {
        #expect(ScreenFit.typed("1e20") == 3840)
        #expect(ScreenFit.typed("1e20", height: true) == 2400)
        #expect(ScreenFit.typed("-1e20") == 240)
        #expect(ScreenFit.typed("99999999999999999999") == 3840)
    }

    @Test func rotate() {
        #expect(Self.phone.rotated == ScreenSize(width: 844, height: 390))
        #expect(Self.phone.rotated.rotated == Self.phone)
    }

    // The pointer's move is in the frame's flipped coordinates, where down is positive and the bottom edge grows going down.
    @Test func dragScalesByZoom() {
        let move = CGSize(width: 50, height: -20)
        #expect(ScreenFit.dragged(Self.phone, edge: .right, by: move, zoom: 0.5) == ScreenSize(width: 490, height: 844))
        #expect(ScreenFit.dragged(Self.phone, edge: .corner, by: move, zoom: 0.5) == ScreenSize(width: 490, height: 804))
        #expect(ScreenFit.dragged(Self.phone, edge: .bottom, by: move, zoom: 0.5) == ScreenSize(width: 390, height: 804))
        #expect(ScreenFit.dragged(Self.phone, edge: .bottom, by: CGSize(width: 0, height: 20), zoom: 0.5).height == 884)
    }

    @Test func dragClamps() {
        #expect(ScreenFit.dragged(Self.phone, edge: .right, by: CGSize(width: -9000, height: 0), zoom: 1).width == 240)
        #expect(ScreenFit.dragged(Self.phone, edge: .corner, by: CGSize(width: 9000, height: 9000), zoom: 1) == ScreenSize(width: 3840, height: 2400))
    }

    @Test func devicesExact() {
        let sizes = ScreenSizes.devices.map { "\($0.name) \($0.size.width) x \($0.size.height)" }
        #expect(sizes == ["Phone 390 x 844", "Small phone 375 x 667", "Tablet 820 x 1180", "Laptop 1280 x 800", "Desktop 1440 x 900"])
        #expect(ScreenSizes.phoneAgent.contains("iPhone"))
    }

    @Test func listOrder() {
        let saved = ScreenSize(width: 600, height: 900)
        let devices = ScreenSizes.devices.map(ScreenSizeItem.device)
        #expect(ScreenSizes.items(saved: [saved]) == devices + [.saved(saved), .save, .fill])
        #expect(ScreenSizes.items(saved: [saved], current: Self.phone) == devices + [.saved(saved), .save, .fill])
        #expect(ScreenSizes.items(saved: [saved], current: saved) == devices + [.saved(saved), .remove, .fill])
        #expect(ScreenSizes.items(saved: []) == devices + [.save, .fill])
    }

    @Test func savingDedupes() {
        let saved = ScreenSize(width: 600, height: 900)
        let file = ScreenSizesFile().saving(saved)
        #expect(file.sizes == [saved])
        #expect(file.saving(saved) == file)
        #expect(file.saving(Self.phone) == file)
        #expect(file.removing(saved).sizes.isEmpty)
        #expect(file.saving(ScreenSize(width: 100, height: 9000)).sizes.last == ScreenSize(width: 240, height: 2400))
    }

    @Test func fileReadsLoose() throws {
        func read(_ json: String) throws -> ScreenSizesFile { try JSONDecoder().decode(ScreenSizesFile.self, from: Data(json.utf8)) }
        #expect(try read("{}").sizes.isEmpty)
        #expect(try read(#"{"sizes":[{"width":0,"height":500},{"width":600,"height":900}]}"#).sizes == [ScreenSize(width: 600, height: 900)])
        #expect(try read(#"{"sizes":[{"width":600},"junk",{"width":600,"height":900},{"width":600,"height":900}]}"#).sizes == [ScreenSize(width: 600, height: 900)])
        #expect(try read(#"{"sizes":[{"width":390,"height":844}]}"#).sizes.isEmpty)
        let file = ScreenSizesFile(sizes: [ScreenSize(width: 600, height: 900)])
        #expect(try JSONDecoder().decode(ScreenSizesFile.self, from: JSONEncoder().encode(file)) == file)
    }
}

@Suite struct ScreenBarFitTests {
    private static let agent: CGFloat = 150
    private static let widths: [CGFloat] = [96, 140, 196, 250, 334, 600]

    @Test func everyShownPieceEndsInsideTheBar() {
        for width in Self.widths + Array(stride(from: 60, through: 900, by: 7)) {
            let layout = ScreenBarFit.place(width: width, agent: Self.agent)
            #expect(layout.listX >= 8)
            #expect(layout.listX + layout.listWidth <= width - 8)
            for (piece, span) in layout.spans {
                #expect(span.lowerBound >= layout.listX + layout.listWidth, "\(piece) at \(width)")
                #expect(span.upperBound <= width - 8, "\(piece) at \(width)")
            }
        }
    }

    @Test func piecesDropInOrderAsTheBarNarrows() {
        let order: [ScreenBarFit.Piece] = [.agent, .fit, .rotate, .fields, .done]
        var last = Set(order)
        for width in stride(from: 900, through: 60, by: -3) {
            let shown = ScreenBarFit.place(width: CGFloat(width), agent: Self.agent).shown
            #expect(shown.isSubset(of: last))
            for (index, piece) in order.enumerated() where shown.contains(piece) {
                #expect(order[(index + 1)...].allSatisfy(shown.contains), "\(piece) shown without a later piece at \(width)")
            }
            last = shown
        }
    }

    @Test func listShrinksToTheRoomLeft() {
        #expect(ScreenBarFit.place(width: 700, agent: Self.agent).listWidth == 124)
        #expect(ScreenBarFit.place(width: 196, agent: Self.agent).listWidth == 124)
        #expect(ScreenBarFit.place(width: 140, agent: Self.agent).listWidth == 124)
        #expect(ScreenBarFit.place(width: 96, agent: Self.agent).listWidth == 80)
        #expect(ScreenBarFit.place(width: 30, agent: Self.agent).listWidth == 40)
        for width in stride(from: 20, through: 900, by: 5) {
            #expect(ScreenBarFit.place(width: CGFloat(width), agent: Self.agent).listWidth >= 40)
        }
    }

    @Test func wholeBarAtWideAndListAndDoneJustFit() {
        #expect(ScreenBarFit.place(width: 700, agent: Self.agent).shown == Set(ScreenBarFit.Piece.allCases))
        #expect(ScreenBarFit.place(width: 204, agent: Self.agent).shown == [.done])
        #expect(ScreenBarFit.place(width: 203, agent: Self.agent).shown.isEmpty)
        #expect(ScreenBarFit.place(width: 96, agent: Self.agent).shown.isEmpty)
    }
}
