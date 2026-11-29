import XCTest
@testable import MacUtils
@testable import MUDesign
@testable import MUPCPower
@testable import MUPCStatus
@testable import MUPower

/// «Свет дома» в приложении: перенос ДБЖ из `MUPCPower` и значок ПК. Ничего не запускается.
@MainActor
final class PowerGlueTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(_ reading: UPSReading, age: TimeInterval = 0) -> UPSSnapshot {
        UPSSnapshot(reading: reading, receivedAt: now.addingTimeInterval(-age), online: true, canShutdown: true, pcName: "Рабочий ПК")
    }

    func testUPSBlockFromSnapshot() {
        XCTAssertNil(PowerGlue.ups(nil, linkedPC: nil, now: now), "ПК не связан — блока нет")
        XCTAssertEqual(PowerGlue.ups(nil, linkedPC: "Офис", now: now), PowerUPS(name: "Офис", onBattery: nil))
        XCTAssertNil(PowerGlue.ups(snapshot(UPSReading()), linkedPC: "Офис", now: now), "ДБЖ не найден — не выдумываем")
        let ac = PowerGlue.ups(snapshot(UPSReading(source: .ac, percent: 100)), linkedPC: "Офис", now: now)
        XCTAssertEqual(ac, PowerUPS(name: "Рабочий ПК", onBattery: false, percent: 100))
        let battery = PowerGlue.ups(snapshot(UPSReading(source: .battery, percent: 64, minutesLeft: 18, onBatterySec: 100, shutdownBy: .viewpower), age: 20),
                                    linkedPC: "Офис", now: now)
        XCTAssertEqual(battery?.onBatterySec, 120)
        XCTAssertEqual(battery?.note, "ПК выключит ViewPower по своей настройке")
        XCTAssertEqual(PowerGlue.ups(snapshot(UPSReading(source: .battery), age: 60), linkedPC: "Офис", now: now)?.onBattery, nil,
                       "старый кадр — не текущее состояние")
    }

    func testPCIconStaysForLightWithoutAddress() {
        XCTAssertFalse(PCStatusItem.shouldShow(iconOn: true, state: .noAddress))
        XCTAssertTrue(PCStatusItem.shouldShow(iconOn: true, state: .noAddress, hasExtra: true))
        XCTAssertFalse(PCStatusItem.shouldShow(iconOn: false, state: .online, hasExtra: true), "значок выключен пользователем")
    }

    func testUnderTestsLightTouchesNothing() {
        XCTAssertFalse(PowerGlue.service.configured)
        XCTAssertNil(PowerGlue.extra(PowerGlue.service))
        XCTAssertEqual(SettingsSection.homeLight.title, "Свет дома")
    }
}
