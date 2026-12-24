import XCTest
@testable import MUDock

/// Слежение за областью: что считать изменением, а что шумом.
final class WindowWatchTests: XCTestCase {
    private let size = WatchPrint.columns * WatchPrint.rows * 3

    /// Отпечаток: всё серое, указанные клетки другие.
    private func print(_ cells: [Int: UInt8] = [:]) -> [UInt8] {
        var print = [UInt8](repeating: 100, count: size)
        for (cell, value) in cells { for channel in 0..<3 { print[cell * 3 + channel] = value } }
        return print
    }

    /// Первые десять секунд прошли спокойно.
    private func learned(ignored: Set<Int> = []) -> WatchDetector {
        var detector = WatchDetector(ignored: ignored)
        detector.frame(print(), now: 0)
        detector.tick(now: 10, isWatched: false)
        return detector
    }

    func testChangeMustHoldTwoSeconds() {
        var detector = learned()
        detector.frame(print([500: 200]), now: 20)
        detector.tick(now: 20, isWatched: false)
        detector.tick(now: 21, isWatched: false)
        XCTAssertFalse(detector.isOn)
        detector.tick(now: 22, isWatched: false)
        XCTAssertTrue(detector.isOn)
        // Вернулось к прежнему числу — красное держится: звонок был.
        detector.frame(print(), now: 30)
        detector.tick(now: 40, isWatched: false)
        XCTAssertTrue(detector.isOn)
        detector.clear()
        detector.tick(now: 50, isWatched: false)
        XCTAssertFalse(detector.isOn)
    }

    func testBlinkIsNotAChange() {
        var detector = learned()
        // Между проверками успело вернуться и смениться снова.
        for second in stride(from: 20.0, to: 30, by: 1) {
            detector.frame(print([500: 200]), now: second)
            detector.tick(now: second, isWatched: false)
            detector.frame(print(), now: second + 0.5)
        }
        XCTAssertFalse(detector.isOn)
    }

    func testConstantMotionIsLearnedButNeighbourIsNot() {
        var detector = WatchDetector()
        for step in 0..<20 { detector.frame(print([7: step % 2 == 0 ? 50 : 200]), now: Double(step) / 2) }
        detector.tick(now: 10, isWatched: false)
        detector.frame(print([7: 90]), now: 12)
        detector.tick(now: 12, isWatched: false)
        detector.tick(now: 15, isWatched: false)
        XCTAssertFalse(detector.isOn, "движется само")
        detector.frame(print([7: 50, 900: 180]), now: 16)
        detector.tick(now: 16, isWatched: false)
        detector.tick(now: 18, isWatched: false)
        XCTAssertTrue(detector.isOn)
        XCTAssertEqual(detector.place, [900])
    }

    /// Одна перемена в первые секунды — не движение: её не теряем.
    func testChangeWhileLearningIsKept() {
        var detector = WatchDetector()
        detector.frame(print(), now: 0)
        detector.frame(print([500: 200]), now: 4)
        for second in 5...12 { detector.tick(now: TimeInterval(second), isWatched: false) }
        XCTAssertTrue(detector.isOn)
    }

    /// Человек в этом окне: не краснеет, а уже красное гаснет.
    func testOwnWorkInWindow() {
        var detector = learned()
        detector.frame(print([500: 200]), now: 20)
        for second in 20...25 { detector.tick(now: TimeInterval(second), isWatched: true) }
        detector.tick(now: 30, isWatched: false)
        detector.tick(now: 33, isWatched: false)
        XCTAssertFalse(detector.isOn, "он это видел сам")
        detector.frame(print([500: 20]), now: 40)
        detector.tick(now: 40, isWatched: false)
        detector.tick(now: 42, isWatched: false)
        XCTAssertTrue(detector.isOn)
        detector.tick(now: 43, isWatched: true)
        XCTAssertFalse(detector.isOn)
    }

    func testIgnoredPlaceWithNeighbours() {
        var detector = learned()
        let cell = WatchPrint.columns + 1
        detector.frame(print([cell: 200]), now: 20)
        detector.tick(now: 20, isWatched: false)
        detector.tick(now: 22, isWatched: false)
        let place = detector.placeWithEdges
        XCTAssertEqual(place.count, 9)
        XCTAssertTrue(place.contains(0))
        var next = learned(ignored: place)
        next.frame(print([cell: 200, cell + 1: 10]), now: 20)
        next.tick(now: 20, isWatched: false)
        next.tick(now: 23, isWatched: false)
        XCTAssertFalse(next.isOn)
        // У края соседей меньше, за строку не заходим.
        var corner = learned()
        corner.frame(print([WatchPrint.columns - 1: 200]), now: 20)
        corner.tick(now: 20, isWatched: false)
        corner.tick(now: 22, isWatched: false)
        XCTAssertEqual(corner.placeWithEdges, [WatchPrint.columns - 2, WatchPrint.columns - 1, 2 * WatchPrint.columns - 2, 2 * WatchPrint.columns - 1])
    }

    /// Окно переехало: буквы рисуются чуть иначе. Красное, которое уже горит, не гаснет.
    func testMoveIsNotAChange() {
        var detector = learned()
        detector.settle(now: 20)
        detector.frame(print([500: 130]), now: 21)
        for second in 21...30 { detector.tick(now: TimeInterval(second), isWatched: false) }
        XCTAssertFalse(detector.isOn)
        detector.frame(print([500: 250]), now: 31)
        detector.tick(now: 31, isWatched: false)
        detector.tick(now: 33, isWatched: false)
        detector.settle(now: 34)
        XCTAssertTrue(detector.isOn)
    }

    /// Захват стоял (экран был заблокирован): что изменилось за это время, видно по первому кадру.
    func testChangeDuringPause() {
        var detector = learned()
        detector.frame(print([500: 200]), now: 5000)
        detector.tick(now: 5000, isWatched: false)
        detector.tick(now: 5002, isWatched: false)
        XCTAssertTrue(detector.isOn)
    }

    // MARK: Отпечаток

    private func pixels(_ width: Int, _ height: Int, _ color: (Int, Int) -> (UInt8, UInt8, UInt8)) -> [UInt8] {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height { for x in 0..<width { (bytes[(y * width + x) * 4], bytes[(y * width + x) * 4 + 1], bytes[(y * width + x) * 4 + 2]) = color(x, y) } }
        return bytes
    }

    func testPrintSeesOneDigitAndColour() {
        let paper = pixels(480, 320) { _, _ in (255, 255, 255) }
        // Штрих 3×20 точек — чем отличаются соседние цифры некрупного счётчика.
        let digit = pixels(480, 320) { x, y in (200..<203).contains(x) && (100..<120).contains(y) ? (30, 30, 30) : (255, 255, 255) }
        let faint = pixels(480, 320) { _, _ in (252, 252, 252) }
        func of(_ bytes: [UInt8]) -> [UInt8] { WatchPrint.of(bytes, width: 480, height: 320, bytesPerRow: 480 * 4) }
        XCTAssertFalse(WatchPrint.changed(of(paper), of(digit)).isEmpty)
        XCTAssertTrue(WatchPrint.changed(of(paper), of(faint)).isEmpty)
        // Та же яркость, другой цвет: серый значок стал красным.
        let gray = pixels(480, 320) { _, _ in (100, 100, 100) }, red = pixels(480, 320) { _, _ in (60, 90, 160) }
        XCTAssertEqual(WatchPrint.changed(of(gray), of(red)).count, WatchPrint.columns * WatchPrint.rows)
    }

    func testWatchPlanIsSmallAndOnlyTheArea() {
        let plan = MiniWindowPlan.watching(CGRect(x: 0.5, y: 0, width: 0.1, height: 0.1), of: CGSize(width: 1000, height: 800))
        XCTAssertEqual(plan.source, CGRect(x: 500, y: 0, width: 100, height: 80))
        XCTAssertEqual([plan.width, plan.height, plan.fps], [200, 160, 2])
        XCTAssertTrue(plan.isWatch)
        let whole = MiniWindowPlan.watching(MiniWindowConfig.whole, of: CGSize(width: 1600, height: 900))
        XCTAssertLessThanOrEqual(whole.width * whole.height, 480 * 320)
    }

    func testSettingsKeepAreaAndRejectBrokenOne() throws {
        var config = MiniWindowConfig(bundleID: "a.b", appName: "A", title: "T", windowID: 1, pid: 2)
        XCTAssertEqual(config.watched, MiniWindowConfig.whole)
        config.watch = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1)
        (config.ignored, config.watchesHidden) = ([1, 2], false)
        XCTAssertEqual(try JSONDecoder().decode(MiniWindowConfig.self, from: JSONEncoder().encode(config)), config)
        let old = try JSONDecoder().decode(MiniWindowConfig.self, from: Data(#"{"bundleID":"a.b","watch":[[2,2],[1,1]]}"#.utf8))
        XCTAssertNil(old.watch)
        XCTAssertTrue(old.watchesHidden)
    }
}
