import XCTest
@testable import MUPower

private func at(_ text: String) -> Date { PowerJSON.date(text)! }
private func span(_ a: String, _ b: String?) -> PowerSpan { PowerSpan(start: at(a), end: b.map(at)) }
private func calendar(_ zone: String) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: zone)!
    return c
}
/// Пояс Mac в тестах — на час западнее дома.
private let mac = calendar("Europe/Madrid")

final class PowerModelTests: XCTestCase {
    private let now = at("2026-11-10T12:00:00Z")

    private func reading(_ power: PowerState = .on, received: Date? = nil, check: Date? = nil, reason: String? = nil) -> PowerReading {
        PowerReading(status: PowerStatus(now: now, power: power, reason: reason, since: power == .unknown ? nil : now.addingTimeInterval(-3600),
                                         lastCheckAt: check ?? now), receivedAt: received ?? now)
    }

    func testPhase() {
        XCTAssertEqual(PowerModel.phase(configured: false, reading: reading(), failure: nil, now: now), .unconfigured)
        XCTAssertEqual(PowerModel.phase(configured: true, reading: nil, failure: nil, now: now), .connecting)
        XCTAssertEqual(PowerModel.phase(configured: true, reading: nil, failure: .piSilent, now: now), .unknown(.piSilent))
        XCTAssertEqual(PowerModel.phase(configured: true, reading: reading(), failure: nil, now: now), .on(since: now.addingTimeInterval(-3600)))
        // Один неудачный опрос не отменяет свежий ответ, а долгое молчание — отменяет.
        XCTAssertEqual(PowerModel.phase(configured: true, reading: reading(.off), failure: .piSilent, now: now.addingTimeInterval(60)),
                       .off(since: now.addingTimeInterval(-3600)))
        XCTAssertEqual(PowerModel.phase(configured: true, reading: reading(.off), failure: .piSilent, now: now.addingTimeInterval(101)),
                       .unknown(.piSilent))
        XCTAssertEqual(PowerModel.phase(configured: true, reading: reading(), failure: .unauthorized, now: now), .unknown(.unauthorized))
        XCTAssertEqual(PowerModel.phase(configured: true, reading: reading(.unknown, reason: "stale"), failure: nil, now: now), .unknown(.stale))
        XCTAssertEqual(PowerModel.phase(configured: true, reading: reading(.unknown, reason: "starting"), failure: nil, now: now), .unknown(.starting))
        // lastCheckAt старый — по часам Pi, даже если часы Mac расходятся.
        XCTAssertEqual(PowerModel.phase(configured: true, reading: reading(check: now.addingTimeInterval(-600)), failure: nil, now: now),
                       .unknown(.stale))
    }

    func testOutageAcrossMidnightIsOneLineAndOnBothDays() {
        // Дома 00:00–02:00 11-го и 23:00–00:00 10-го уже склеены ботом; у Mac это 22:00–01:00.
        let schedule = PowerSchedule(days: [], outages: [span("2026-11-10T21:00:00Z", "2026-11-11T00:00:00Z")])
        let today = PowerModel.day(now, calendar: mac), tomorrow = PowerModel.day(now.addingTimeInterval(86_400), calendar: mac)
        let text = PowerText(calendar: mac)
        XCTAssertEqual(PowerModel.outages(schedule, in: today).map(text.span), ["22:00–01:00"])
        XCTAssertEqual(PowerModel.outages(schedule, in: tomorrow).map(text.span), ["22:00–01:00"])
        XCTAssertEqual(PowerModel.segments(schedule.outages, in: today, now: now), [.init(from: 22.0 / 24, to: 1)])
        XCTAssertEqual(PowerModel.segments(schedule.outages, in: tomorrow, now: now), [.init(from: 0, to: 1.0 / 24)])
        // 23:00–01:00 дома = 22:00–00:00 у Mac: один отрезок, завтра его нет.
        let evening = PowerSchedule(days: [], outages: [span("2026-11-10T21:00:00Z", "2026-11-10T23:00:00Z")])
        XCTAssertEqual(PowerModel.outages(evening, in: today).map(text.span), ["22:00–00:00"])
        XCTAssertEqual(PowerModel.outages(evening, in: tomorrow), [])
    }

    func testDaylightSavingDaysInDifferentZones() {
        // Европа переводит часы 29 марта и 25 октября, Америка — 8 марта и 1 ноября.
        let cases: [(zone: String, noon: String, hours: Double)] = [
            ("Europe/Madrid", "2026-03-29T12:00:00Z", 23), ("Europe/Madrid", "2026-10-25T12:00:00Z", 25),
            ("America/New_York", "2026-03-08T17:00:00Z", 23), ("America/New_York", "2026-11-01T17:00:00Z", 25),
            ("America/New_York", "2026-03-29T17:00:00Z", 24),
        ]
        for c in cases {
            let day = PowerModel.day(at(c.noon), calendar: calendar(c.zone))
            XCTAssertEqual(day.duration, c.hours * 3600, "\(c.zone) \(c.noon)")
            let all = PowerModel.segments([PowerSpan(start: day.start, end: day.end)], in: day, now: day.end)
            XCTAssertEqual(all, [.init(from: 0, to: 1)])
        }
        // Дом уже перевёл часы, а Mac ещё нет: тот же момент — другая разница.
        let text = PowerText(calendar: calendar("America/New_York"))
        XCTAssertEqual(text.clock(at("2026-03-01T12:00:00Z")), "07:00")
        XCTAssertEqual(text.clock(at("2026-03-15T12:00:00Z")), "08:00")
    }

    func testPublishedNeedsBothHomeDays() {
        let day = PowerModel.day(now, calendar: mac) // 23:00Z 9-го — 23:00Z 10-го
        func home(_ date: String, _ start: String) -> PowerSchedule.Day { .init(date: date, dayStart: at(start), status: "applies") }
        let first = home("2026-11-10", "2026-11-09T22:00:00Z"), second = home("2026-11-11", "2026-11-10T22:00:00Z")
        XCTAssertTrue(PowerModel.isPublished(PowerSchedule(days: [first, second], outages: []), day: day))
        XCTAssertFalse(PowerModel.isPublished(PowerSchedule(days: [first], outages: []),
                                              day: PowerModel.day(now.addingTimeInterval(86_400), calendar: mac)))
    }

    func testOffTimeSkipsUnknown() {
        let history = PowerHistory(from: at("2026-11-01T00:00:00Z"), trackingSince: at("2026-11-08T10:00:00Z"),
                                   outages: [span("2026-11-10T06:00:00Z", "2026-11-10T09:00:00Z"), span("2026-11-10T11:00:00Z", nil)],
                                   gaps: [span("2026-11-10T07:00:00Z", "2026-11-10T08:00:00Z")])
        XCTAssertEqual(PowerModel.offTime(history, in: PowerModel.day(now, calendar: mac), now: now), 3 * 3600)
        let week = PowerModel.week(history, now: now, calendar: mac)
        XCTAssertEqual(week.count, 7)
        XCTAssertNil(week[0].off, "до начала наблюдения — не «0 часов»")
        XCTAssertEqual(week[5].off, 0)
        XCTAssertEqual(PowerText.hours(30_600), "8,5")
    }

    func testBarLabel() {
        let text = PowerText(calendar: mac)
        let schedule = PowerSchedule(days: [], outages: [span("2026-11-10T12:25:00Z", "2026-11-10T14:00:00Z")])
        func label(_ phase: PowerPhase, _ mode: PowerBarMode = .notable, soon: TimeInterval = 1800) -> String? {
            text.barLabel(phase, schedule: schedule, mode: mode, soon: soon, now: now)?.text
        }
        XCTAssertEqual(label(.off(since: now.addingTimeInterval(-47 * 60))), "нет 47 мин")
        XCTAssertEqual(label(.on(since: now.addingTimeInterval(-3600))), "через 25 мин")
        XCTAssertNil(label(.on(since: now), soon: 900))
        XCTAssertEqual(label(.on(since: now.addingTimeInterval(-3600)), .always, soon: 900), "1 ч")
        XCTAssertEqual(label(.unknown(.piSilent)), "свет —")
        XCTAssertNil(label(.off(since: now), .never))
        XCTAssertNil(label(.unconfigured))
    }

    /// Бот решает по ДБЖ ПК (`source: "ups"`, пока ПК включён) — так и подписано; иначе как раньше.
    func testSourceSubtitle() {
        let text = PowerText(calendar: mac)
        func status(_ source: String?) -> PowerReading {
            PowerReading(status: PowerStatus(now: now, power: .off, since: now.addingTimeInterval(-3600), source: source, lastCheckAt: now),
                         receivedAt: now)
        }
        let since = now.addingTimeInterval(-3600)
        XCTAssertEqual(text.subtitle(.off(since: since), reading: status("ups"), now: now), "с 12:00 · по ДБЖ ПК")
        XCTAssertEqual(text.subtitle(.off(since: since), reading: status("lamp"), now: now), "с 12:00 · по лампочке")
        XCTAssertEqual(text.subtitle(.off(since: since), reading: status("router"), now: now), "с 12:00 · по роутеру · точность ниже")
    }

    func testUnknownNeverShownAsCurrent() {
        let text = PowerText(calendar: mac)
        let old = reading(.on, received: now)
        XCTAssertEqual(text.subtitle(.unknown(.piSilent), reading: old, now: now.addingTimeInterval(900)),
                       "в 13:00 свет был · Pi не отвечает")
        XCTAssertEqual(text.title(.unknown(.piSilent), now: now), "Состояние неизвестно")
    }

    func testUPSLogRecordsOnlyChanges() {
        var log = PowerUPSLog()
        log.note(onBattery: false, at: now)
        log.note(onBattery: false, at: now)
        log.note(onBattery: nil, at: now)
        XCTAssertEqual(log.events, [])
        log.note(onBattery: true, at: now.addingTimeInterval(1))
        log.note(onBattery: nil, at: now.addingTimeInterval(2))
        log.note(onBattery: false, at: now.addingTimeInterval(3))
        XCTAssertEqual(log.events.map(\.text), ["сеть вернулась", "переход на батарею"])
        XCTAssertEqual(PowerUPS(name: "ПК", onBattery: false).subtitle, "заряд: ДБЖ не сообщает · осталось: —")
        XCTAssertEqual(PowerUPS(name: "ПК", onBattery: nil, percent: 90).subtitle, "ПК не в сети")
        XCTAssertEqual(PowerUPS(name: "ПК", onBattery: nil, note: "ПК выключился в 14:05").subtitle, "ПК выключился в 14:05")
    }
}

final class PowerNotifierTests: XCTestCase {
    private let noon = at("2026-11-10T12:00:00Z")
    private let notifier = PowerNotifier(text: PowerText(calendar: mac))
    private var memory = PowerNoticeMemory()
    private var settings = PowerNoticeSettings()

    private func step(_ phase: PowerPhase, _ minutes: Double = 0, schedule: PowerSchedule? = nil, history: PowerHistory? = nil) -> [PowerNotice] {
        notifier.step(&memory, phase: phase, schedule: schedule, history: history, settings: settings, now: noon.addingTimeInterval(minutes * 60))
    }

    func testLostAndBackOnceWithDuration() {
        let on = PowerPhase.on(since: noon.addingTimeInterval(-3 * 3600))
        XCTAssertEqual(step(on), [], "первое знакомство — не событие")
        let off = PowerPhase.off(since: noon.addingTimeInterval(60))
        let lost = step(off, 2)
        XCTAssertEqual(lost.map(\.title), ["Свет пропал"])
        XCTAssertTrue(lost[0].detail.contains("был 3 ч 1 мин"), lost[0].detail)
        XCTAssertEqual(step(off, 3), [])
        XCTAssertEqual(step(.unknown(.piSilent), 4), [])
        XCTAssertEqual(step(off, 5), [], "связь вернулась, свет тот же")
        XCTAssertEqual(step(.on(since: noon.addingTimeInterval(135 * 60)), 136).map(\.title), ["Свет есть (не было 2 ч 14 мин)"])
    }

    func testRestartDoesNotRepeat() throws {
        _ = step(.on(since: noon.addingTimeInterval(-60)))
        _ = step(.off(since: noon), 1)
        memory = try JSONDecoder().decode(PowerNoticeMemory.self, from: JSONEncoder().encode(memory))
        XCTAssertEqual(step(.off(since: noon), 2), [])
    }

    func testAfterSleepOneSummary() {
        _ = step(.on(since: noon.addingTimeInterval(-3600)))
        let history = PowerHistory(from: noon, trackingSince: noon, outages: [
            span("2026-11-10T13:00:00Z", "2026-11-10T14:00:00Z"), span("2026-11-10T15:00:00Z", "2026-11-10T15:30:00Z"),
        ], gaps: [])
        let out = step(.on(since: at("2026-11-10T15:30:00Z")), 300, history: history)
        XCTAssertEqual(out.map(\.kind), [.summary])
        XCTAssertTrue(out[0].detail.contains("Отключений: 2"), out[0].detail)
    }

    func testSoonWarningOnceAndFromCacheWithoutConnection() {
        let schedule = PowerSchedule(days: [], outages: [span("2026-11-10T12:30:00Z", "2026-11-10T15:00:00Z")])
        let out = step(.unknown(.piSilent), 5, schedule: schedule)
        XCTAssertEqual(out.map(\.title), ["Через 25 мин отключение по графику"])
        XCTAssertEqual(out[0].detail, "13:30–16:00 · по сохранённому графику")
        XCTAssertEqual(step(.on(since: noon), 6, schedule: schedule).filter { $0.kind == .soon }, [])
    }

    func testPiSilentAfterTenMinutesOnce() {
        XCTAssertEqual(step(.unknown(.piSilent), 0), [])
        XCTAssertEqual(step(.unknown(.piSilent), 9), [])
        XCTAssertEqual(step(.unknown(.piSilent), 10).map(\.kind), [.silent])
        XCTAssertEqual(step(.unknown(.piSilent), 30), [])
    }

    func testScheduleChangeAndNewTomorrow() {
        let today = PowerSchedule.Day(date: "2026-11-10", dayStart: at("2026-11-09T22:00:00Z"), status: "applies")
        let tomorrow = PowerSchedule.Day(date: "2026-11-11", dayStart: at("2026-11-10T22:00:00Z"), status: "applies")
        let first = PowerSchedule(days: [today], outages: [span("2026-11-10T16:00:00Z", "2026-11-10T18:00:00Z")])
        XCTAssertEqual(step(.connecting, 0, schedule: first), [])
        let changed = PowerSchedule(days: [today], outages: [span("2026-11-10T16:00:00Z", "2026-11-10T19:00:00Z")])
        XCTAssertEqual(step(.connecting, 1, schedule: changed),
                       [PowerNotice(kind: .schedule, title: "График на сегодня изменился", detail: "Было 17:00–19:00, стало 17:00–20:00")])
        let added = PowerSchedule(days: [today, tomorrow], outages: changed.outages)
        XCTAssertEqual(step(.connecting, 2, schedule: added).map(\.title), ["Появился график на завтра"])
        XCTAssertEqual(step(.connecting, 3, schedule: added), [])
    }

    func testQuietHoursSwallowWithoutRepeatingLater() {
        let night = at("2026-11-10T23:30:00Z").timeIntervalSince(noon) / 60
        _ = step(.on(since: noon), night - 1)
        XCTAssertEqual(step(.off(since: noon.addingTimeInterval(night * 60)), night), [])
        XCTAssertEqual(step(.off(since: noon.addingTimeInterval(night * 60)), night + 9 * 60), [])
    }

    func testSwitchedOffKindsAreSilent() {
        settings.lost = false
        _ = step(.on(since: noon))
        XCTAssertEqual(step(.off(since: noon.addingTimeInterval(60)), 2), [])
    }
}
