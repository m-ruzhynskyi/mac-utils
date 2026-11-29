import XCTest
@testable import MacUtils
import MULink
import MUPCPower

/// ДБЖ ПК (MOON-7): перенос `status.power` из MU Link в `MUPCPower`, окно только при связи, подписи страницы.
@MainActor
final class PCPowerGlueTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testReadingCarriesEveryField() {
        let p = LinkPower(source: .battery, percent: 40, minutesLeft: 6, via: .nut, onBatterySec: 105, low: true,
                          shutdownBy: .share, shutdownInSec: 75, shuttingDown: true)
        XCTAssertEqual(PCPowerGlue.reading(p), UPSReading(source: .battery, percent: 40, minutesLeft: 6, via: .nut, onBatterySec: 105, low: true,
                                                          shutdownBy: .share, shutdownInSec: 75, shuttingDown: true))
        XCTAssertEqual(PCPowerGlue.reading(LinkPower()), UPSReading(), "старый Share: unknown")
    }

    func testSnapshotOnlyWhenOnlineAndShutdownOnlyWithCap() {
        let status = LinkStatus(name: "DESKTOP-1", os: "Windows", uptime: 1, app: "Mac Utils Share", version: "1",
                                power: LinkPower(source: .battery, shutdownBy: .viewpower))
        XCTAssertNil(PCPowerGlue.snapshot(status: status, receivedAt: t0, state: .connecting(attempt: 1), caps: [LinkWire.Cap.shutdown], pcName: "Рабочий ПК"),
                     "нет связи — нет окна ДБЖ")
        XCTAssertNil(PCPowerGlue.snapshot(status: nil, receivedAt: t0, state: .online(pingMs: 9), caps: [], pcName: "Рабочий ПК"))
        let linked = PCPowerGlue.snapshot(status: status, receivedAt: t0, state: .online(pingMs: 9), caps: LinkPCCore.defaultCaps, pcName: "Рабочий ПК")
        XCTAssertEqual(linked?.canShutdown, true)
        XCTAssertEqual(linked?.pcName, "Рабочий ПК", "имя — как на Mac («Переименовать»)")
        let old = PCPowerGlue.snapshot(status: status, receivedAt: t0, state: .online(pingMs: 9), caps: [LinkWire.Cap.lock, LinkWire.Cap.clipImage], pcName: "")
        XCTAssertEqual(old?.canShutdown, false, "Share без shutdown — кнопки нет")
        XCTAssertEqual(old?.pcName, "DESKTOP-1", "имени на Mac нет — от ПК")
    }

    func testPageCopy() {
        XCTAssertEqual(PCPowerCopy.stateTitle(nil, now: t0), "Нет связи с ПК")
        let vp = UPSSnapshot(reading: UPSReading(source: .ac, via: .viewpower, shutdownBy: .viewpower), receivedAt: t0, online: true,
                             canShutdown: true, pcName: "Рабочий ПК")
        XCTAssertEqual(PCPowerCopy.stateTitle(vp, now: t0), "Рабочий ПК: от сети")
        XCTAssertEqual(PCPowerCopy.guardTitle(vp.reading), "ПК выключает ViewPower")
        XCTAssertTrue(PCPowerCopy.stateSubtitle(vp).contains("его настройки Mac Utils не читает"))
        let none = UPSSnapshot(reading: UPSReading(), receivedAt: t0, online: true, canShutdown: true, pcName: "Рабочий ПК")
        XCTAssertEqual(PCPowerCopy.stateTitle(none, now: t0), "ДБЖ не найден")
    }
}
