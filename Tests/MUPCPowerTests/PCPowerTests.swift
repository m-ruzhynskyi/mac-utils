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
        // ПК шлёт кадр раз в 10 с; между кадрами Mac считает сам.
        func at(_ sec: Int) -> UPSSnapshot {
            var x = r; x.onBatterySec = sec; x.shutdownInSec = 180 - sec
            return snap(x, at: TimeInterval(sec))
        }
        XCTAssertEqual(n.step(at(110), now: t0.addingTimeInterval(119)), [], "ещё 61 с — рано")
        XCTAssertEqual(n.step(at(130), now: t0.addingTimeInterval(133)),
                       [.shutdownSoon(title: "Рабочий ПК выключится через 0:47", detail: "Сохраните работу в стриме")])
        XCTAssertEqual(n.step(at(150), now: t0.addingTimeInterval(150)), [], "один раз")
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

    // MARK: ревью #234

    /// П. 1: свет пропал, Mac уснул на 2 ч. Тот же старый кадр после пробуждения — ни «выключится через 0:00», ни окна.
    func testOldFrameAfterSleepIsSilent() {
        var n = UPSNotifier()
        let r = UPSReading(source: .battery, via: .nut, onBatterySec: 10, shutdownBy: .share, shutdownInSec: 170)
        XCTAssertEqual(n.step(snap(r), now: t0).map(\.title), ["Рабочий ПК на батарее — пропал свет"])
        let later = t0.addingTimeInterval(2 * 3600)
        XCTAssertTrue(snap(r).isStale(now: later))
        XCTAssertEqual(n.step(snap(r), now: later), [], "старый кадр после сна — событий нет")
        XCTAssertFalse(UPSFreshness().usable(snap(r), now: later), "окно и отсчёт по нему не показываются")
        // Свежий кадр — снова обычная работа (ещё 20 с до выключения — «выключится через 0:20»).
        let fresh = UPSSnapshot(reading: UPSReading(source: .battery, onBatterySec: 160, shutdownBy: .share, shutdownInSec: 20),
                                receivedAt: later, online: true, canShutdown: true, pcName: "Рабочий ПК")
        XCTAssertEqual(n.step(fresh, now: later).map(\.title), ["Рабочий ПК выключится через 0:20"])
        // От сети кадр не стареет: «свет есть» верно и позже.
        XCTAssertFalse(snap(ac).isStale(now: later))
    }

    /// П. 1б: переподключение после сна — кадр, полученный до пробуждения, не годится, даже если он моложе 25 с.
    func testFramesFromBeforeWakeAreNotUsable() {
        var f = UPSFreshness()
        XCTAssertNil(f.tick(now: t0, uptime: 100))
        XCTAssertNil(f.tick(now: t0.addingTimeInterval(1), uptime: 101))
        XCTAssertNil(f.tick(now: t0.addingTimeInterval(15), uptime: 115), "App Nap: таймер опоздал на 14 с, но часы шли вместе — не сон")
        let before = snap(UPSReading(source: .battery, shutdownBy: .viewpower), at: 3)
        XCTAssertEqual(f.tick(now: t0.addingTimeInterval(20), uptime: 116), t0.addingTimeInterval(15),
                       "стенные часы ушли на 5 с, время работы Mac — на 1 с: Mac спал; засыпание — последний шаг")
        XCTAssertFalse(f.usable(before, now: t0.addingTimeInterval(20)), "кадр до сна")
        XCTAssertTrue(f.usable(snap(UPSReading(source: .battery, shutdownBy: .viewpower), at: 21), now: t0.addingTimeInterval(22)))
        var g = UPSFreshness()
        g.wake(now: t0.addingTimeInterval(100))
        XCTAssertFalse(g.usable(snap(UPSReading(source: .battery), at: 90), now: t0.addingTimeInterval(101)), "didWake")
    }

    /// П. 2: ПК выключился (Share), связь пропала, через 2 ч ПК снова от сети — не «выключение отменено», а тишина
    /// («снова в сети» скажет «ПК в строке меню»).
    func testPCThatShutDownIsNotCancelled() {
        var n = UPSNotifier()
        _ = n.step(snap(UPSReading(source: .battery, shutdownBy: .share, shutdownInSec: 50)), now: t0)
        XCTAssertEqual(n.step(snap(UPSReading(source: .battery, shutdownBy: .share, shuttingDown: true)), now: t0), [])
        n.linkLost(at: t0)
        let back = t0.addingTimeInterval(2 * 3600)
        XCTAssertEqual(n.step(snap(ac, at: 2 * 3600), now: back), [], "ПК выключился — не «выключение отменено»")
        XCTAssertFalse(n.inOutage)
        // Связь пропадала, но выключения не видели (роутер погас) — «Свет вернулся» без «отменено».
        var m = UPSNotifier()
        _ = m.step(snap(UPSReading(source: .battery, shutdownBy: .share, shutdownInSec: 170)), now: t0)
        m.linkLost(at: t0)
        XCTAssertEqual(m.step(snap(ac, at: 600), now: t0.addingTimeInterval(600)),
                       [.restored(title: "Свет вернулся", detail: "Рабочий ПК снова от сети")])
        // Без обрыва связи отсчёт Share отменён по-настоящему — как раньше.
        var k = UPSNotifier()
        _ = k.step(snap(UPSReading(source: .battery, shutdownBy: .share, shutdownInSec: 170)), now: t0)
        XCTAssertEqual(k.step(snap(ac, at: 20), now: t0.addingTimeInterval(20)).first?.detail, "Рабочий ПК снова от сети, выключение отменено")
    }

    // MARK: повторное ревью #234

    private func restored(_ uptime: Int?, after: TimeInterval) -> UPSSnapshot {
        UPSSnapshot(reading: ac, receivedAt: t0.addingTimeInterval(after), online: true, canShutdown: true, pcName: "Рабочий ПК", uptime: uptime)
    }

    /// ViewPower выключил ПК (Share не шлёт `shuttingDown`), через 2 ч ПК включили — тишина: `uptime` меньше обрыва.
    func testViewPowerShutDownIsSilent() {
        var n = UPSNotifier()
        _ = n.step(snap(UPSReading(source: .battery, via: .viewpower, onBatterySec: 60, shutdownBy: .viewpower)), now: t0)
        n.linkLost(at: t0.addingTimeInterval(5))
        XCTAssertEqual(n.step(restored(300, after: 7200), now: t0.addingTimeInterval(7200)), [],
                       "Windows работает 5 мин, а связи не было 2 ч — ПК выключался; «снова в сети» скажет #233")
        XCTAssertFalse(n.inOutage)
    }

    /// Share выключил ПК, пока Mac спал (засыпание — начало обрыва).
    func testShareShutDownDuringMacSleepIsSilent() {
        var n = UPSNotifier()
        _ = n.step(snap(UPSReading(source: .battery, shutdownBy: .share, shutdownInSec: 175)), now: t0)
        n.linkLost(at: t0.addingTimeInterval(10))
        XCTAssertEqual(n.step(restored(600, after: 7200), now: t0.addingTimeInterval(7200)), [])
    }

    /// Погас только роутер: ПК жив, `uptime` больше обрыва — «Свет вернулся», без «отменено».
    func testOnlyRouterWentDownSaysRestored() {
        var n = UPSNotifier()
        _ = n.step(snap(UPSReading(source: .battery, via: .viewpower, shutdownBy: .viewpower)), now: t0)
        n.linkLost(at: t0.addingTimeInterval(5))
        XCTAssertEqual(n.step(restored(10 * 3600, after: 600), now: t0.addingTimeInterval(600)),
                       [.restored(title: "Свет вернулся", detail: "Рабочий ПК снова от сети")])
        // Старый Share без uptime — как раньше: «Свет вернулся».
        var m = UPSNotifier()
        _ = m.step(snap(UPSReading(source: .battery)), now: t0)
        m.linkLost(at: t0)
        XCTAssertEqual(m.step(restored(nil, after: 600), now: t0.addingTimeInterval(600)).map(\.title), ["Свет вернулся"])
    }
}
