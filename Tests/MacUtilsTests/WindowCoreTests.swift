import CoreGraphics
import MUCore
import XCTest

/// Общий для переключателя и Dock разбор окон WindowServer.
final class WindowCoreTests: XCTestCase {
    private func info(layer: Int = 0, alpha: Double? = 1, size: CGSize = CGSize(width: 400, height: 300), title: String? = "Письмо") -> [String: Any] {
        var info: [String: Any] = [kCGWindowLayer as String: layer, kCGWindowOwnerPID as String: Int32(10), kCGWindowNumber as String: UInt32(7),
                                   kCGWindowBounds as String: CGRect(origin: CGPoint(x: -5, y: 2), size: size).dictionaryRepresentation]
        info[kCGWindowAlpha as String] = alpha
        info[kCGWindowName as String] = title
        return info
    }

    func testOrdinaryWindow() throws {
        let entry = try XCTUnwrap(CGWindowEntry(info: info()))
        XCTAssertEqual(entry.id, 7)
        XCTAssertEqual(entry.pid, 10)
        XCTAssertEqual(entry.frame, CGRect(x: -5, y: 2, width: 400, height: 300))
        XCTAssertEqual(entry.title, "Письмо")
        XCTAssertEqual(CGWindowEntry(info: info(alpha: nil, title: nil))?.title, "", "без «Записи экрана» заголовка нет")
    }

    func testServiceWindowsAreSkipped() {
        XCTAssertNil(CGWindowEntry(info: info(layer: 25)))
        XCTAssertNil(CGWindowEntry(info: info(alpha: 0)))
        XCTAssertNil(CGWindowEntry(info: info(size: CGSize(width: 99, height: 300))))
        XCTAssertNil(CGWindowEntry(info: info(size: CGSize(width: 400, height: 59))))
        XCTAssertNil(CGWindowEntry(info: [:]))
    }

    func testThumbnailSizeKeepsProportionsAndNeverUpscales() {
        XCTAssertTrue(WindowThumbnail.pixelSize(CGSize(width: 1920, height: 960), maxSide: 480) == (960, 480))
        XCTAssertTrue(WindowThumbnail.pixelSize(CGSize(width: 200, height: 100), maxSide: 480) == (400, 200))
        XCTAssertTrue(WindowThumbnail.pixelSize(.zero, maxSide: 480) == (1, 1))
    }
}
