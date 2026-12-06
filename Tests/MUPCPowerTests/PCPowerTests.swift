import XCTest
@testable import MUPCPower

/// Что показывать о ДБЖ без связи с ПК.
final class UPSLastTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15 08:00 UTC
    private var utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }()

    private func snap(_ r: UPSReading) -> UPSSnapshot { UPSSnapshot(reading: r, receivedAt: t0, online: true, pcName: "Рабочий ПК") }

    func testFrameWithoutUPSIsNotRemembered() {
        XCTAssertNil(UPSLast(snap(UPSReading())))
        XCTAssertEqual(UPSLast(snap(UPSReading(source: .battery, percent: 40, low: true))),
                       UPSLast(pcName: "Рабочий ПК", at: t0, onBattery: true, percent: 40))
    }

    func testOffOnlyWhenLinkDroppedOnBattery() {
        var ac = UPSLast(pcName: "ПК", at: t0, onBattery: false)
        ac.linkDropped(at: t0.addingTimeInterval(15))
        XCTAssertNil(ac.offAt, "от сети — просто не в сети")
        var late = UPSLast(pcName: "ПК", at: t0, onBattery: true)
        late.linkDropped(at: t0.addingTimeInterval(600))
        XCTAssertNil(late.offAt, "обрыв через 10 минут после кадра — когда выключился, неизвестно")
        var battery = UPSLast(pcName: "ПК", at: t0, onBattery: true)
        battery.linkDropped(at: t0.addingTimeInterval(28))
        battery.linkDropped(at: t0.addingTimeInterval(50))
        XCTAssertEqual(battery.offAt, t0.addingTimeInterval(28), "первый обрыв")
    }

    func testOfflineText() {
        let now = t0.addingTimeInterval(1800)
        XCTAssertEqual(UPSText.offline(nil, now: now, calendar: utc), "ПК не в сети")
        var last = UPSLast(pcName: "ПК", at: t0, onBattery: false)
        XCTAssertEqual(UPSText.offline(last, now: now, calendar: utc), "ПК не в сети · последние данные ДБЖ в 08:00")
        last.percent = 64
        XCTAssertEqual(UPSText.offline(last, now: now, calendar: utc), "ПК не в сети · последние данные ДБЖ в 08:00 (заряд 64 %)")
        XCTAssertEqual(UPSText.offline(last, now: t0.addingTimeInterval(86_400), calendar: utc),
                       "ПК не в сети · последние данные ДБЖ в 15 янв. 08:00 (заряд 64 %)")
        last.offAt = t0.addingTimeInterval(20)
        XCTAssertEqual(UPSText.offline(last, now: now, calendar: utc), "ПК выключился в 08:00")
    }
}

/// ДБЖ ПК (MOON-7): фазы, тексты и машина уведомлений — чистые функции, без окон и сети. Только показ: ПК выключает
/// приложение ДБЖ (ViewPower) по своим настройкам, Mac им не управляет.
final class PCPowerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func snap(_ r: UPSReading, at: TimeInterval = 0) -> UPSSnapshot {
        UPSSnapshot(reading: r, receivedAt: t0.addingTimeInterval(at), online: true, pcName: "Рабочий ПК")
    }

    private let ac = UPSReading(source: .ac, via: .viewpower)

    func testPhase() {
        XCTAssertEqual(UPSPhase.of(UPSReading()), .unknown)
        XCTAssertEqual(UPSPhase.of(ac), .ac)
        XCTAssertEqual(UPSPhase.of(UPSReading(source: .battery)), .battery)
        XCTAssertEqual(UPSPhase.of(UPSReading(source: .battery, low: true)), .low)
        XCTAssertFalse(UPSPhase.ac.isOutage)
        XCTAssertTrue(UPSPhase.low.isOutage)
        XCTAssertTrue(UPSPhase.battery.isOutage)
    }

    func testClockAndTimeOnBatteryRunsFromReceiveTime() {
        XCTAssertEqual(UPSText.clock(75), "1:15")
        XCTAssertEqual(UPSText.clock(0), "0:00")
        XCTAssertEqual(UPSText.clock(-5), "0:00")
        XCTAssertEqual(UPSText.clock(3725), "1:02:05")
        let s = snap(UPSReading(source: .battery, onBatterySec: 30))
        XCTAssertEqual(UPSText.onBattery(s, now: t0.addingTimeInterval(45)), 75)
        XCTAssertNil(UPSText.onBattery(snap(UPSReading(source: .battery)), now: t0), "старый Share без onBatterySec")
    }

    /// Окно «Пропал свет» (макет viewpower): с какого времени, сколько осталось, откуда данные.
    func testOutageWindowTexts() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        // t0 — 08:00 UTC; кадр через 75 с на батарее → перешёл в 07:58:45.
        let s = snap(UPSReading(source: .battery, percent: 80, minutesLeft: 25, via: .viewpower, onBatterySec: 75))
        XCTAssertEqual(UPSText.outageStart(s), t0.addingTimeInterval(-75))
        XCTAssertEqual(UPSText.outageLine(s, calendar: utc), "Рабочий ПК на ДБЖ с 07:58 — сохраните работу в стриме.")
        XCTAssertEqual(UPSText.outageLine(snap(UPSReading(source: .battery)), calendar: utc),
                       "Рабочий ПК работает от ДБЖ — сохраните работу в стриме.", "старый Share без onBatterySec")
        XCTAssertEqual(UPSText.outageLine(snap(UPSReading(source: .battery, onBatterySec: 600, low: true)), calendar: utc),
                       "Батарея ДБЖ садится — сохраните работу")

        XCTAssertEqual(UPSText.remainingTile(s.reading)?.value, "≈ 25 мин")
        XCTAssertEqual(UPSText.remainingTile(s.reading)?.caption, "осталось")
        XCTAssertEqual(UPSText.remainingTile(UPSReading(source: .battery, minutesLeft: 80))?.value, "≈ 1 ч 20 мин")
        XCTAssertNil(UPSText.remainingTile(UPSReading(source: .battery)), "ДБЖ не сообщает — плитки нет")
        XCTAssertNil(UPSText.remainingTile(UPSReading(source: .battery, minutesLeft: 0)))

        XCTAssertEqual(UPSText.sourceLine(s.reading), "По ДБЖ ПК (ViewPower)")
        XCTAssertEqual(UPSText.sourceLine(UPSReading(source: .battery, via: .viewpower, low: true)),
                       "По ДБЖ ПК (ViewPower) · ПК выключится по настройкам ViewPower")
        XCTAssertEqual(UPSText.sourceLine(UPSReading(source: .battery, via: .nut)), "По ДБЖ ПК (NUT)")
        XCTAssertEqual(UPSText.sourceLine(UPSReading(source: .battery, low: true)), "По ДБЖ ПК · ПК выключится по настройкам приложения ДБЖ")
    }

    func testDurationWords() {
        XCTAssertEqual(UPSText.duration(0), "меньше минуты")
        XCTAssertEqual(UPSText.duration(59), "меньше минуты")
        XCTAssertEqual(UPSText.duration(-5), "меньше минуты")
        XCTAssertEqual(UPSText.duration(42 * 60 + 30), "42 мин")
        XCTAssertEqual(UPSText.duration(2 * 3600), "2 ч")
        XCTAssertEqual(UPSText.duration(6 * 3600 + 10 * 60), "6 ч 10 мин")
    }

    /// «Свет вернулся» — с длительностью от перехода на батарею (а не от первого кадра Mac).
    func testRestoredSaysHowLong() {
        var n = UPSNotifier()
        _ = n.step(snap(UPSReading(source: .battery, via: .viewpower, onBatterySec: 120), at: 0), now: t0)
        XCTAssertEqual(n.outageSince, t0.addingTimeInterval(-120))
        _ = n.step(snap(UPSReading(source: .battery, via: .viewpower, onBatterySec: 1300), at: 1180), now: t0.addingTimeInterval(1180))
        let back = n.step(snap(ac, at: 2400), now: t0.addingTimeInterval(2400))
        XCTAssertEqual(back.first?.text, "Свет вернулся. Без света было 42 мин")
        XCTAssertNil(n.outageSince, "следующая пропажа — с нуля")
    }

    func testTexts() {
        XCTAssertEqual(UPSText.summary(snap(UPSReading(source: .battery, via: .viewpower, onBatterySec: 75)), now: t0), "на батарее 1:15")
        XCTAssertEqual(UPSText.summary(snap(UPSReading(source: .battery, low: true)), now: t0), "на батарее · садится")
        XCTAssertEqual(UPSText.summary(snap(ac), now: t0), "от сети")
        XCTAssertNil(UPSText.summary(snap(UPSReading()), now: t0), "ДБЖ не найден")
        XCTAssertEqual(UPSText.chargeTile(UPSReading(source: .battery)).caption, "заряд: ДБЖ не сообщает")
        XCTAssertEqual(UPSText.chargeTile(UPSReading(source: .battery, percent: 80)).value, "80 %")
    }

    /// Пропал свет → «на батарее, заряд N %» один раз; свет вернулся → «Свет вернулся»; повторные кадры — без повторов.
    func testOutageThenRestored() {
        var n = UPSNotifier()
        XCTAssertEqual(n.step(snap(ac), now: t0), [], "от сети при запуске — тихо")
        let battery = UPSReading(source: .battery, percent: 80, via: .viewpower, onBatterySec: 2)
        let first = n.step(snap(battery), now: t0)
        XCTAssertEqual(first, [.onBattery(title: "Рабочий ПК на батарее, заряд 80 %", detail: "")])
        XCTAssertEqual(first.first?.text, "Рабочий ПК на батарее, заряд 80 %", "Toast — одной строкой, без кнопок")
        XCTAssertEqual(n.step(snap(battery, at: 10), now: t0.addingTimeInterval(10)), [], "каждые 10 с — без повторов")
        XCTAssertEqual(n.step(snap(UPSReading(source: .battery, percent: 70, low: true), at: 20), now: t0.addingTimeInterval(20)), [],
                       "«садится» — без отдельного уведомления")
        let restored = n.step(snap(ac, at: 30), now: t0.addingTimeInterval(30))
        // Перешёл на батарею за 2 с до первого кадра, вернулся через 30 с — 32 с без света.
        XCTAssertEqual(restored, [.restored(title: "Свет вернулся", detail: "Без света было меньше минуты")])
        XCTAssertEqual(restored.first?.text, "Свет вернулся. Без света было меньше минуты")
        XCTAssertEqual(n.step(snap(ac, at: 40), now: t0.addingTimeInterval(40)), [])
        XCTAssertEqual(n.step(snap(battery, at: 50), now: t0.addingTimeInterval(50)).count, 1, "новая пропажа — снова уведомление")
    }

    /// Заряд ДБЖ не сообщает (`percent == nil`) — без процентов.
    func testOnBatteryWithoutPercent() {
        var n = UPSNotifier()
        XCTAssertEqual(n.step(snap(UPSReading(source: .battery, via: .nut)), now: t0), [.onBattery(title: "Рабочий ПК на батарее", detail: "")])
    }

    /// Связь пропала, пока ПК был на батарее (свежий кадр) — один раз «не на связи — вероятно, выключился».
    func testLinkDroppedOnBatterySaysOffOnce() {
        var n = UPSNotifier()
        let battery = snap(UPSReading(source: .battery, percent: 40, onBatterySec: 60))
        _ = n.step(battery, now: t0)
        let off = n.linkDropped(last: battery, at: t0.addingTimeInterval(15))
        XCTAssertEqual(off, .pcOff(title: "Рабочий ПК не на связи — вероятно, выключился", detail: ""))
        XCTAssertEqual(off?.text, "Рабочий ПК не на связи — вероятно, выключился")
        XCTAssertTrue(n.lostDuringOutage)
        // Связь вернулась (погас только роутер), ПК ещё на батарее — и снова пропала: второй раз не говорим.
        let again = snap(UPSReading(source: .battery, percent: 30), at: 60)
        XCTAssertEqual(n.step(again, now: t0.addingTimeInterval(60)), [], "та же пропажа — «на батарее» не повторяется")
        XCTAssertNil(n.linkDropped(last: again, at: t0.addingTimeInterval(70)), "один раз за пропажу")
        // Свет вернулся — следующая пропажа снова может сказать «выключился».
        _ = n.step(UPSSnapshot(reading: ac, receivedAt: t0.addingTimeInterval(100), online: true, pcName: "Рабочий ПК", uptime: 10 * 3600),
                   now: t0.addingTimeInterval(100))
        let next = snap(UPSReading(source: .battery), at: 200)
        _ = n.step(next, now: t0.addingTimeInterval(200))
        XCTAssertNotNil(n.linkDropped(last: next, at: t0.addingTimeInterval(210)))
    }

    /// Связь пропала от сети, без свежего кадра (сон Mac, кадр устарел) или вообще без кадра — молчать.
    func testLinkDroppedWithoutFreshBatteryFrameIsSilent() {
        var n = UPSNotifier()
        _ = n.step(snap(ac), now: t0)
        XCTAssertNil(n.linkDropped(last: snap(ac), at: t0), "от сети — это «ПК пропал» в строке меню, не ДБЖ")
        var m = UPSNotifier()
        let battery = snap(UPSReading(source: .battery))
        _ = m.step(battery, now: t0)
        XCTAssertNil(m.linkDropped(last: battery, at: t0.addingTimeInterval(2 * 3600)), "кадр до сна Mac устарел")
        XCTAssertNil(m.linkDropped(last: nil, at: t0.addingTimeInterval(2 * 3600)), "свежего кадра нет")
        XCTAssertTrue(m.lostDuringOutage, "обрыв всё равно учтён")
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
                       [.onBattery(title: "Рабочий ПК на батарее, заряд 80 %", detail: "")])
    }

    func testEmptyNameFallsBack() {
        XCTAssertEqual(UPSSnapshot(reading: ac, receivedAt: t0, online: true, pcName: "").pcName, "ПК")
    }

    // MARK: ревью #234

    /// П. 1: свет пропал, Mac уснул на 2 ч. Тот же старый кадр после пробуждения — ни уведомлений, ни окна.
    func testOldFrameAfterSleepIsSilent() {
        var n = UPSNotifier()
        let r = UPSReading(source: .battery, via: .nut, onBatterySec: 10)
        XCTAssertEqual(n.step(snap(r), now: t0).map(\.title), ["Рабочий ПК на батарее"])
        let later = t0.addingTimeInterval(2 * 3600)
        XCTAssertTrue(snap(r).isStale(now: later))
        XCTAssertEqual(n.step(snap(r), now: later), [], "старый кадр после сна — событий нет")
        XCTAssertFalse(UPSFreshness().usable(snap(r), now: later), "окно по нему не показывается")
        // От сети кадр не стареет: «свет есть» верно и позже.
        XCTAssertFalse(snap(ac).isStale(now: later))
    }

    /// П. 1б: переподключение после сна — кадр, полученный до пробуждения, не годится, даже если он моложе 25 с.
    func testFramesFromBeforeWakeAreNotUsable() {
        var f = UPSFreshness()
        XCTAssertNil(f.tick(now: t0, uptime: 100))
        XCTAssertNil(f.tick(now: t0.addingTimeInterval(1), uptime: 101))
        XCTAssertNil(f.tick(now: t0.addingTimeInterval(15), uptime: 115), "App Nap: таймер опоздал на 14 с, но часы шли вместе — не сон")
        let before = snap(UPSReading(source: .battery), at: 3)
        XCTAssertEqual(f.tick(now: t0.addingTimeInterval(20), uptime: 116), t0.addingTimeInterval(15),
                       "стенные часы ушли на 5 с, время работы Mac — на 1 с: Mac спал; засыпание — последний шаг")
        XCTAssertFalse(f.usable(before, now: t0.addingTimeInterval(20)), "кадр до сна")
        XCTAssertTrue(f.usable(snap(UPSReading(source: .battery), at: 21), now: t0.addingTimeInterval(22)))
        var g = UPSFreshness()
        g.wake(now: t0.addingTimeInterval(100))
        XCTAssertFalse(g.usable(snap(UPSReading(source: .battery), at: 90), now: t0.addingTimeInterval(101)), "didWake")
    }

    // MARK: повторное ревью #234

    private func restored(_ uptime: Int?, after: TimeInterval) -> UPSSnapshot {
        UPSSnapshot(reading: ac, receivedAt: t0.addingTimeInterval(after), online: true, pcName: "Рабочий ПК", uptime: uptime)
    }

    /// ViewPower выключил ПК, через 2 ч ПК включили — тишина: `uptime` меньше обрыва («снова в сети» скажет #233).
    func testPCThatShutDownIsSilentOnRestore() {
        var n = UPSNotifier()
        _ = n.step(snap(UPSReading(source: .battery, via: .viewpower, onBatterySec: 60)), now: t0)
        n.linkLost(at: t0.addingTimeInterval(5))
        XCTAssertEqual(n.step(restored(300, after: 7200), now: t0.addingTimeInterval(7200)), [],
                       "Windows работает 5 мин, а связи не было 2 ч — ПК выключался")
        XCTAssertFalse(n.inOutage)
    }

    /// ПК выключился, пока Mac спал (засыпание — начало обрыва).
    func testShutDownDuringMacSleepIsSilent() {
        var n = UPSNotifier()
        _ = n.step(snap(UPSReading(source: .battery)), now: t0)
        n.linkLost(at: t0.addingTimeInterval(10))
        XCTAssertEqual(n.step(restored(600, after: 7200), now: t0.addingTimeInterval(7200)), [])
    }

    /// Погас только роутер: ПК жив, `uptime` больше обрыва — «Свет вернулся».
    func testOnlyRouterWentDownSaysRestored() {
        var n = UPSNotifier()
        _ = n.step(snap(UPSReading(source: .battery, via: .viewpower)), now: t0)
        n.linkLost(at: t0.addingTimeInterval(5))
        XCTAssertEqual(n.step(restored(10 * 3600, after: 600), now: t0.addingTimeInterval(600)),
                       [.restored(title: "Свет вернулся", detail: "Без света было 10 мин")])
        // Старый Share без uptime — как раньше: «Свет вернулся».
        var m = UPSNotifier()
        _ = m.step(snap(UPSReading(source: .battery)), now: t0)
        m.linkLost(at: t0)
        XCTAssertEqual(m.step(restored(nil, after: 600), now: t0.addingTimeInterval(600)).map(\.title), ["Свет вернулся"])
    }
}
