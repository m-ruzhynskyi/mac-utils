import XCTest
import MUL10n
@testable import MUPCRemote

/// «Уведомления ПК» (этап ④): события из смены `status`.
final class PCEventLogTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_765_350_000)
    private func snap(_ version: String = "1.4.98", battery: Bool? = false, percent: Int? = nil, rdp: Bool? = nil) -> PCEventLog.Snapshot {
        .init(app: "MU Station", version: version, onBattery: battery, batteryPercent: percent, rdpActive: rdp)
    }

    func testFirstStatusIsOnlyRemembered() {
        var log = PCEventLog()
        XCTAssertTrue(log.observe("main", snap(battery: true, rdp: false), knownVersion: nil, at: t0).isEmpty)
        XCTAssertTrue(log.recent("main", now: t0).isEmpty)
    }

    func testUpdateSeenAcrossLaunchesAndOnlyUpwards() {
        var log = PCEventLog()
        let e = log.observe("main", snap("1.5.0"), knownVersion: "1.4.98", at: t0)
        XCTAssertEqual(e, [.init(.updated(app: "MU Station", version: "1.5.0"), at: t0)])
        XCTAssertTrue(log.observe("main", snap("1.4.98"), knownVersion: "1.5.0", at: t0).isEmpty, "откат — не «обновление»")
        XCTAssertTrue(PCEventLog.isNewer("1.10.0", than: "1.9.9"))
        XCTAssertFalse(PCEventLog.isNewer("1.4", than: "1.4.0"))
    }

    func testPowerAndRDPTransitions() {
        var log = PCEventLog()
        log.observe("main", snap(rdp: true), knownVersion: "1.4.98", at: t0)
        log.observe("main", snap(battery: true, percent: 64, rdp: true), knownVersion: "1.4.98", at: t0.addingTimeInterval(60))
        log.observe("main", snap(battery: true, percent: 60, rdp: false), knownVersion: "1.4.98", at: t0.addingTimeInterval(120))
        log.observe("main", snap(battery: false, rdp: false), knownVersion: "1.4.98", at: t0.addingTimeInterval(180))
        XCTAssertEqual(log.recent("main", now: t0.addingTimeInterval(200)).map(\.kind), [.backOnAC, .rdpDisconnected, .onBattery(percent: 64)],
                       "новые сверху, не больше трёх")
        XCTAssertTrue(log.recent("main", now: t0.addingTimeInterval(25 * 3600)).isEmpty, "только за сутки")
        log.forget("main")
        XCTAssertTrue(log.recent("main", now: t0).isEmpty)
    }

    func testRDPClosedOnThisMacIsNoEvent() {
        var log = PCEventLog()
        log.observe("main", .init(app: "MU Station", version: "1", rdpActive: true, rdpFromThisMac: true), knownVersion: nil, at: t0)
        XCTAssertTrue(log.observe("main", .init(app: "MU Station", version: "1", rdpActive: false), knownVersion: nil, at: t0).isEmpty,
                      "сеанс закрыли здесь же")
    }

    func testLogDoesNotGrow() {
        var log = PCEventLog()
        log.observe("main", snap(battery: false), knownVersion: nil, at: t0)
        for i in 1...40 {
            log.observe("main", snap(battery: i % 2 == 1), knownVersion: nil, at: t0.addingTimeInterval(Double(i) * 60))
        }
        XCTAssertEqual(log.recent("main", now: t0.addingTimeInterval(2400)).count, PCEventLog.maxShown)
        XCTAssertLessThanOrEqual(log.storedCount("main"), PCEventLog.keepMax)
    }

    func testUnknownPowerOrConsoleMakesNoEvent() {
        var log = PCEventLog()
        log.observe("main", snap(battery: nil, rdp: nil), knownVersion: nil, at: t0)
        XCTAssertTrue(log.observe("main", snap(battery: true, rdp: false), knownVersion: nil, at: t0).isEmpty,
                      "ДБЖ не был известен, RDP не было — переход не считается")
    }

    func testTexts() {
        let before = MUL10n.language
        defer { MUL10n.language = before }
        MUL10n.language = .ru
        XCTAssertEqual(PCRemoteText.eventText(.init(.updated(app: "MU Station", version: "1.5.0"), at: t0)), "Обновление поставлено: MU Station 1.5.0")
        XCTAssertEqual(PCRemoteText.eventText(.init(.onBattery(percent: 64), at: t0)), "ДБЖ: пропал свет, от батареи 64 %")
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(PCRemoteText.eventTime(t0.addingTimeInterval(-86_400), now: t0, calendar: cal), "вчера")
        MUL10n.language = .en
        XCTAssertEqual(PCRemoteText.eventText(.init(.rdpDisconnected, at: t0)), "RDP disconnected — the session keeps running without a screen")
    }
}
