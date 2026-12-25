import AppKit
import XCTest
@testable import MUDesign
@testable import MUScreenShare

/// Плашка транслирующего: куда перетащили, край экрана, смена мониторов и масштаба, что тянет, а что нажимается.
@MainActor
final class ShareBarPlaceTests: XCTestCase {
    private let area = NSRect(x: 0, y: 70, width: 1440, height: 800)
    private let size = NSSize(width: 500, height: 50)

    func testStandardIsTopCenter() {
        XCTAssertEqual(ShareBarPlace.standard(screen: "a", area: area).frame(size: size, area: area), NSRect(x: 470, y: 812, width: 500, height: 50))
    }

    func testDragKeepsPlaceAndGrowsFromIt() {
        let drag = ShareBarDrag(mouse: NSPoint(x: 480, y: 820), frame: NSRect(x: 470, y: 812, width: 500, height: 50))
        let place = drag.place(mouse: NSPoint(x: 380, y: 520), screen: "a", area: area)
        XCTAssertEqual(place.frame(size: size, area: area), NSRect(x: 370, y: 512, width: 500, height: 50))
        // Раскрытый раздел: середина и верхний край на месте.
        XCTAssertEqual(place.frame(size: NSSize(width: 560, height: 250), area: area), NSRect(x: 340, y: 312, width: 560, height: 250))
    }

    func testNeverLeavesScreen() {
        let drag = ShareBarDrag(mouse: .zero, frame: NSRect(x: 470, y: 812, width: 500, height: 50))
        for mouse in [NSPoint(x: -9000, y: -9000), NSPoint(x: 9000, y: 9000)] {
            let place = drag.place(mouse: mouse, screen: "a", area: area)
            XCTAssertTrue(area.contains(place.frame(size: size, area: area)))
            XCTAssertTrue(area.contains(place.frame(size: NSSize(width: 600, height: 300), area: area)))
            XCTAssertTrue((0...1).contains(place.x) && (0...1).contains(place.y), "такое место читается обратно")
        }
    }

    /// Другой монитор или масштаб: та же доля, целиком на экране.
    func testSurvivesOtherScreenSize() {
        let place = ShareBarPlace(screen: "a", x: 0.75, y: 0.5)
        let other = NSRect(x: -2560, y: 200, width: 2560, height: 1400)
        let frame = place.frame(size: size, area: other)
        XCTAssertEqual(frame.midX, -640)
        XCTAssertEqual(frame.maxY, 900)
        let small = NSRect(x: 0, y: 0, width: 640, height: 400)
        XCTAssertTrue(small.contains(place.frame(size: size, area: small)))
    }

    func testSavedPlaceRoundTripAndGarbage() throws {
        let place = ShareBarPlace(screen: "a", x: 0.25, y: 0.5)
        XCTAssertEqual(ShareBarPlace.decode(try JSONEncoder().encode(place)), place)
        for bad in [nil, Data(), Data("{}".utf8), Data(#"{"screen":"a","x":3,"y":0}"#.utf8)] { XCTAssertNil(ShareBarPlace.decode(bad)) }
    }

    /// Подпись и пустое место тянут плашку, кнопки — нет. Окно на экран не выводится.
    func testTitleDragsButtonsDoNot() throws {
        let host = FirstMouseHostingView(rootView: ShareBarView(code: "4829173056", viewers: 2) { _ in })
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let y = host.bounds.midY
        func drags(_ x: CGFloat) -> Bool { host.hitTest(NSPoint(x: x, y: y)) is ShareBarDragArea.DragView }
        XCTAssertTrue(drags(4), "край плашки")
        XCTAssertTrue(drags(50), "подпись «Вас видят»")
        XCTAssertFalse(drags(host.bounds.maxX - 40), "«Завершить»")
        let shares = stride(from: CGFloat(2), to: host.bounds.maxX - 2, by: 4).map(drags)
        XCTAssertGreaterThan(shares.filter { !$0 }.count, shares.count / 2, "кнопки занимают большую часть")
    }
}
