import XCTest
@testable import MacUtils
import MULink
import MUPCPower

/// ДБЖ ПК (MOON-7): перенос `status.power` из MU Link в `MUPCPower`, окно только при связи, подписи страницы.
/// Только показ: окно ДБЖ выключить ПК не предлагает (ручное выключение из меню ПК — PCRemotePower, §6.8).
@MainActor
final class PCPowerGlueTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testReadingCarriesEveryField() {
        let p = LinkPower(source: .battery, percent: 40, minutesLeft: 6, via: .nut, onBatterySec: 105, low: true)
        XCTAssertEqual(PCPowerGlue.reading(p), UPSReading(source: .battery, percent: 40, minutesLeft: 6, via: .nut, onBatterySec: 105, low: true))
        XCTAssertEqual(PCPowerGlue.reading(LinkPower()), UPSReading(), "старый Share: unknown")
    }

    func testSnapshotOnlyWhenOnline() {
        let status = LinkStatus(name: "DESKTOP-1", os: "Windows", uptime: 1, app: "Mac Utils Share", version: "1",
                                power: LinkPower(source: .battery, via: .viewpower))
        XCTAssertNil(PCPowerGlue.snapshot(status: status, receivedAt: t0, state: .connecting(attempt: 1), pcName: "Рабочий ПК"),
                     "нет связи — нет окна ДБЖ")
        XCTAssertNil(PCPowerGlue.snapshot(status: nil, receivedAt: t0, state: .online(pingMs: 9), pcName: "Рабочий ПК"))
        let linked = PCPowerGlue.snapshot(status: status, receivedAt: t0, state: .online(pingMs: 9), pcName: "Рабочий ПК")
        XCTAssertEqual(linked?.pcName, "Рабочий ПК", "имя — как на Mac («Переименовать»)")
        let unnamed = PCPowerGlue.snapshot(status: status, receivedAt: t0, state: .online(pingMs: 9), pcName: "")
        XCTAssertEqual(unnamed?.pcName, "DESKTOP-1", "имени на Mac нет — от ПК")
    }

    /// Старый Share (ранние беты): `shutdown` в caps и поля `shutdownBy`/`shuttingDown` в `status` — Mac разбирает status
    /// без ошибки, показывает только состояние ДБЖ и нигде не предлагает выключить ПК.
    func testOldShareWithShutdownFieldsShowsOnlyState() throws {
        let hello = #"{"v":1,"type":"hello","id":"h","role":"pc","app":"Mac Utils Share","version":"1","caps":["lock","clip-image","shutdown"],"pub":"p","nonce":"n","sig":"s"}"#
        XCTAssertNoThrow(try LinkCodec.decode(hello))
        let text = #"{"v":1,"type":"status","id":"s2","name":"DESKTOP-1","os":"Windows","uptime":600,"app":"Mac Utils Share","version":"1","power":{"source":"battery","percent":72,"minutesLeft":null,"via":"nut","onBatterySec":105,"low":false,"shutdownBy":"share","shutdownInSec":75,"shuttingDown":true}}"#
        guard case .status(let status) = try LinkCodec.decode(text).message else { return XCTFail("status") }
        let s = try XCTUnwrap(PCPowerGlue.snapshot(status: status, receivedAt: t0, state: .online(pingMs: 9), pcName: "Рабочий ПК"))
        XCTAssertEqual(s.reading, UPSReading(source: .battery, percent: 72, via: .nut, onBatterySec: 105))
        XCTAssertEqual(UPSPhase.of(s.reading), .battery, "shuttingDown старого Share не читается — фаза по source")
        let copy = [PCPowerCopy.rowSubtitle(s, now: t0), PCPowerCopy.stateTitle(s, now: t0), PCPowerCopy.stateSubtitle(s),
                    PCPowerCopy.rowSubtitle(nil, now: t0)]
        XCTAssertEqual(PCPowerCopy.stateTitle(s, now: t0), "Рабочий ПК: на батарее 1:45")
        for line in copy { XCTAssertFalse(line.localizedCaseInsensitiveContains("выключ"), line) }
        var n = UPSNotifier()
        let notices = n.step(s, now: t0)
        XCTAssertEqual(notices, [.onBattery(title: "Рабочий ПК на батарее, заряд 72 %", detail: "")])
    }

    func testPageCopy() {
        XCTAssertEqual(PCPowerCopy.stateTitle(nil, now: t0), "Нет связи с ПК")
        let vp = UPSSnapshot(reading: UPSReading(source: .ac, via: .viewpower), receivedAt: t0, online: true, pcName: "Рабочий ПК")
        XCTAssertEqual(PCPowerCopy.stateTitle(vp, now: t0), "Рабочий ПК: от сети")
        XCTAssertTrue(PCPowerCopy.stateSubtitle(vp).contains("настройки не читаются"))
        let none = UPSSnapshot(reading: UPSReading(), receivedAt: t0, online: true, pcName: "Рабочий ПК")
        XCTAssertEqual(PCPowerCopy.stateTitle(none, now: t0), "ДБЖ не найден")
    }
}
