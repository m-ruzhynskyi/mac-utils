import XCTest
@testable import MUPCPower

/// ДБЖ ПК (MOON-7): фазы, тексты и машина уведомлений — чистые функции, без окон и сети.
final class PCPowerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func snap(_ r: UPSReading, at: TimeInterval = 0, canShutdown: Bool = true) -> UPSSnapshot {
        UPSSnapshot(reading: r, receivedAt: t0.addingTimeInterval(at), online: true, canShutdown: canShutdown, pcName: "Рабочий ПК")
    }

    private let ac = UPSReading(source: .ac, via: .viewpower, shutdownBy: .viewpower)

    func testPhase() {
        XCTAssertEqual(UPSPhase.of(UPSReading()), .unknown)
        XCTAssertEqual(UPSPhase.of(ac), .ac)
        XCTAssertEqual(UPSPhase.of(UPSReading(source: .battery)), .battery)
        XCTAssertEqual(UPSPhase.of(UPSReading(source: .battery, low: true)), .low)
        XCTAssertEqual(UPSPhase.of(UPSReading(source: .battery, shuttingDown: true)), .shuttingDown)
        XCTAssertEqual(UPSPhase.of(UPSReading(source: .ac, shuttingDown: true)), .shuttingDown, "выключение по команде при свете")
        XCTAssertFalse(UPSPhase.ac.isOutage)
        XCTAssertTrue(UPSPhase.low.isOutage)
    }

    func testClockAndCountdownRunsFromReceiveTime() {
        XCTAssertEqual(UPSText.clock(75), "1:15")
        XCTAssertEqual(UPSText.clock(0), "0:00")
        XCTAssertEqual(UPSText.clock(-5), "0:00")
        XCTAssertEqual(UPSText.clock(3725), "1:02:05")
        let s = snap(UPSReading(source: .battery, onBatterySec: 30, shutdownBy: .share, shutdownInSec: 150))
        XCTAssertEqual(UPSText.onBattery(s, now: t0.addingTimeInterval(45)), 75)
        XCTAssertEqual(UPSText.shutdownIn(s, now: t0.addingTimeInterval(45)), 105)
        XCTAssertEqual(UPSText.shutdownIn(s, now: t0.addingTimeInterval(500)), 0, "не уходит в минус")
        XCTAssertNil(UPSText.shutdownIn(snap(UPSReading(source: .battery, shutdownBy: .viewpower, shutdownInSec: 99)), now: t0),
                     "отсчёт только у Share: настройки ViewPower не читаем")
    }

    func testTextsForViewPowerShareAndOff() {
        let vp = snap(UPSReading(source: .battery, via: .viewpower, onBatterySec: 75, shutdownBy: .viewpower))
        XCTAssertEqual(UPSText.whoShutsDown(vp, now: t0), "ПК выключит ViewPower по своей настройке")
        XCTAssertEqual(UPSText.guardTile(vp, now: t0).value, "ViewPower")
        XCTAssertEqual(UPSText.summary(vp, now: t0), "на батарее 1:15 · выключит ViewPower")
        let share = snap(UPSReading(source: .battery, onBatterySec: 105, shutdownBy: .share, shutdownInSec: 75))
        XCTAssertEqual(UPSText.whoShutsDown(share, now: t0), "Mac Utils Share выключит ПК через 1:15")
        XCTAssertEqual(UPSText.guardTile(share, now: t0.addingTimeInterval(28)).value, "0:47")
        XCTAssertEqual(UPSText.summary(share, now: t0), "на батарее 1:45 · выключение через 1:15")
        XCTAssertEqual(UPSText.summary(snap(UPSReading(source: .battery, low: true, shutdownBy: .off)), now: t0), "на батарее · садится")
        XCTAssertEqual(UPSText.summary(snap(ac), now: t0), "от сети")
        XCTAssertNil(UPSText.summary(snap(UPSReading()), now: t0), "ДБЖ не найден")
        XCTAssertEqual(UPSText.chargeTile(UPSReading(source: .battery)).caption, "заряд: ДБЖ не сообщает")
        XCTAssertEqual(UPSText.chargeTile(UPSReading(source: .battery, percent: 80)).value, "80 %")
    }

    /// Пропал свет → «на батарее» один раз; свет вернулся → «Свет вернулся»; повторные кадры — без повторов.
    func testOutageThenRestoredViewPower() {
        var n = UPSNotifier()
        XCTAssertEqual(n.step(snap(ac), now: t0), [], "от сети при запуске — тихо")
        let battery = UPSReading(source: .battery, via: .viewpower, onBatterySec: 2, shutdownBy: .viewpower)
        XCTAssertEqual(n.step(snap(battery), now: t0), [.onBattery(title: "Рабочий ПК на батарее — пропал свет",
                                                                    detail: "ПК выключит ViewPower по своей настройке")])
        XCTAssertEqual(n.step(snap(battery, at: 10), now: t0.addingTimeInterval(10)), [], "каждые 10 с — без повторов")
        XCTAssertEqual(n.step(snap(ac, at: 20), now: t0.addingTimeInterval(20)), [.restored(title: "Свет вернулся", detail: "Рабочий ПК снова от сети")])
        XCTAssertEqual(n.step(snap(ac, at: 30), now: t0.addingTimeInterval(30)), [])
        XCTAssertEqual(n.step(snap(battery, at: 40), now: t0.addingTimeInterval(40)).count, 1, "новая пропажа — снова уведомление")
    }

    /// Share: отсчёт; за 60 с — «выключится через …» один раз; свет вернулся — «выключение отменено».
    func testShareCountdownWarnsOnceAndCancelsOnRestore() {
        var n = UPSNotifier()
        _ = n.step(snap(ac), now: t0)
        let r = UPSReading(source: .battery, via: .nut, onBatterySec: 0, shutdownBy: .share, shutdownInSec: 180)
        let first = n.step(snap(r), now: t0)
        XCTAssertEqual(first, [.onBattery(title: "Рабочий ПК на батарее — пропал свет", detail: "Mac Utils Share выключит ПК через 3:00")])
        XCTAssertEqual(n.step(snap(r), now: t0.addingTimeInterval(119)), [], "ещё 61 с — рано")
        XCTAssertEqual(n.step(snap(r), now: t0.addingTimeInterval(133)),
                       [.shutdownSoon(title: "Рабочий ПК выключится через 0:47", detail: "Сохраните работу в стриме")])
        XCTAssertEqual(n.step(snap(r), now: t0.addingTimeInterval(150)), [], "один раз")
        XCTAssertEqual(n.step(snap(ac, at: 160), now: t0.addingTimeInterval(160)),
                       [.restored(title: "Свет вернулся", detail: "Рабочий ПК снова от сети, выключение отменено")])
    }

    func testLowAndShuttingDownWarnOnce() {
        var n = UPSNotifier()
        let low = UPSReading(source: .battery, low: true, shutdownBy: .viewpower)
        XCTAssertEqual(n.step(snap(low), now: t0).map(\.title), ["Рабочий ПК на батарее — пропал свет", "Рабочий ПК скоро выключится"],
                       "Mac запустили посреди пропажи, батарея уже садится")
        XCTAssertEqual(n.step(snap(UPSReading(source: .battery, low: true, shutdownBy: .viewpower, shuttingDown: true)), now: t0), [],
                       "«скоро выключится» уже было")
        var m = UPSNotifier()
        _ = m.step(snap(UPSReading(source: .battery, shutdownBy: .viewpower)), now: t0)
        XCTAssertEqual(m.step(snap(UPSReading(source: .battery, shutdownBy: .viewpower, shuttingDown: true)), now: t0).map(\.title),
                       ["Рабочий ПК выключается"])
    }

    /// Нет данных (ViewPower закрыли, кабель выдернули) — не сбрасывает пропажу и не шумит; старый Share — только source.
    func testUnknownKeepsStateAndOldShareWorks() {
        var n = UPSNotifier()
        _ = n.step(snap(UPSReading(source: .battery)), now: t0)
        XCTAssertEqual(n.step(snap(UPSReading()), now: t0), [])
        XCTAssertTrue(n.inOutage)
        XCTAssertEqual(n.step(snap(UPSReading(source: .ac)), now: t0).map(\.title), ["Свет вернулся"])
        var old = UPSNotifier()
        XCTAssertEqual(old.step(snap(UPSReading(source: .battery, percent: 80)), now: t0),
                       [.onBattery(title: "Рабочий ПК на батарее — пропал свет", detail: "Сохраните работу в стриме")])
    }

    func testEmptyNameFallsBack() {
        XCTAssertEqual(UPSSnapshot(reading: ac, receivedAt: t0, online: true, canShutdown: false, pcName: "").pcName, "ПК")
    }
}
