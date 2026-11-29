import SwiftUI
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

    func testPanelHeightLimitedByScreen() {
        XCTAssertEqual(PCPanelController.height(content: 640.4, room: 900), 641)
        XCTAssertEqual(PCPanelController.height(content: 1000, room: 806), 766)
    }

    /// Ревью #243: содержимое выросло или сжалось — контейнер сообщает новую высоту. Окно за пределами экрана.
    func testPanelReportsHeightWhenContentChanges() {
        let service = PowerGlue.service
        _ = NSApplication.shared
        var heights: [CGFloat] = []
        let view = PCPanelView(power: service, monitor: PCStatusCenter.monitor,
                               actions: PCStatusActions(connect: { _ in }, openSettings: {}), openLightSettings: {})
        let host = NSHostingView(rootView: PCPanelContainer(panel: view) { heights.append($0) })
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: PCPanelController.width, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.orderBack(nil)
        defer {
            service.ups = nil
            window.contentView = nil
            window.close()
        }
        func settle() { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.2)); host.layoutSubtreeIfNeeded() }
        settle()
        let before = heights.last ?? 0
        XCTAssertGreaterThan(before, 0)
        service.ups = PowerUPS(name: "ПК", onBattery: false, percent: 90)
        settle()
        XCTAssertGreaterThan(heights.last ?? 0, before + 40)
        service.ups = nil
        settle()
        XCTAssertEqual(heights.last ?? 0, before, accuracy: 1)
    }

    func testUnderTestsLightTouchesNothing() {
        XCTAssertFalse(PowerGlue.service.configured)
        XCTAssertNil(PowerGlue.extra(PowerGlue.service))
        XCTAssertEqual(SettingsSection.homeLight.title, "Свет дома")
    }
}
