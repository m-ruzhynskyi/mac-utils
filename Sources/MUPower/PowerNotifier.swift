import Foundation

/// Настройки уведомлений.
package struct PowerNoticeSettings: Equatable, Sendable {
    package var lost = true
    package var back = true
    package var soon = true
    package var soonMinutes = 30
    package var returnSoon = false
    package var schedule = true
    package var morning = false
    package var silent = true
    package var quiet = true

    package init() {}

    /// 23:00–07:00: без всплывающих окон.
    package func isQuiet(_ now: Date, calendar: Calendar) -> Bool {
        guard quiet else { return false }
        let hour = calendar.component(.hour, from: now)
        return hour >= 23 || hour < 7
    }
}

package struct PowerNotice: Equatable, Sendable {
    package enum Kind: Equatable, Sendable { case lost, back, soon, schedule, silent, summary }
    package var kind: Kind
    package var title: String
    package var detail: String
    package init(kind: Kind, title: String, detail: String) { self.kind = kind; self.title = title; self.detail = detail }
}

/// Что уже сказано. Переживает перезапуск, чтобы не повторяться.
package struct PowerNoticeMemory: Codable, Equatable, Sendable {
    package var power: PowerState?
    package var since: Date?
    package var seenAt: Date?
    /// Ключи показанных предупреждений → когда.
    package var shown: [String: Date] = [:]
    /// Отключения по графику, известные в прошлый раз, по датам дома.
    package var plan: [String: [Date]] = [:]
    package var silentSince: Date?
    package var morning: Date?
    package init() {}
}

package struct PowerNotifier: Sendable {
    package var text: PowerText

    package init(text: PowerText) { self.text = text }

    /// Переходы старше — уже новость из истории, а не уведомление.
    static let oldAfter: TimeInterval = 12 * 3_600
    static let awayAfter: TimeInterval = 600

    package func step(_ memory: inout PowerNoticeMemory, phase: PowerPhase, schedule: PowerSchedule?, history: PowerHistory?,
                      settings: PowerNoticeSettings, now: Date) -> [PowerNotice] {
        var out: [PowerNotice] = []
        transitions(&memory, phase: phase, schedule: schedule, history: history, settings: settings, now: now, into: &out)
        silence(&memory, phase: phase, settings: settings, now: now, into: &out)
        if let schedule {
            warnings(&memory, phase: phase, schedule: schedule, settings: settings, now: now, into: &out)
            changes(&memory, schedule: schedule, settings: settings, now: now, into: &out)
        }
        memory.shown = memory.shown.filter { now.timeIntervalSince($0.value) < 3 * 86_400 }
        // В тихие часы всё отмечено сказанным, но окон нет.
        return settings.isQuiet(now, calendar: text.calendar) ? [] : out
    }

    private func transitions(_ memory: inout PowerNoticeMemory, phase: PowerPhase, schedule: PowerSchedule?, history: PowerHistory?,
                             settings: PowerNoticeSettings, now: Date, into out: inout [PowerNotice]) {
        let power: PowerState, since: Date
        switch phase {
        case let .on(s): power = .on; since = s
        case let .off(s): power = .off; since = s
        default: return
        }
        let (old, oldSince, seen) = (memory.power, memory.since, memory.seenAt)
        memory.power = power; memory.since = since; memory.seenAt = now
        guard let old, let oldSince else { return } // первое знакомство
        let away = seen.map { now.timeIntervalSince($0) > Self.awayAfter } ?? false
        // Пока Mac спал, свет мог пропасть и вернуться несколько раз — об этом одно окно.
        if away, let seen, let history {
            let missed = history.outages.filter { $0.start > seen }
            if missed.count > 1 || (missed.count == 1 && power == old) {
                let total = missed.reduce(0) { $0 + ($1.end ?? now).timeIntervalSince($1.start) }
                if settings.lost || settings.back {
                    out.append(PowerNotice(kind: .summary, title: power == .on ? L("Пока вас не было, свет пропадал") : L("Света снова нет"),
                                           detail: power == .on ? L("Отключений: %lld · без света %@ · сейчас свет есть", missed.count, PowerText.duration(total))
                                                      : L("Отключений: %lld · без света %@ · сейчас свет отсутствует", missed.count, PowerText.duration(total))))
                }
                return
            }
        }
        guard power != old, now.timeIntervalSince(since) < Self.oldAfter else { return }
        if power == .off, settings.lost {
            var parts = [text.when(since, now: now)]
            if let current = PowerModel.currentOutage(schedule, at: now), let end = current.end {
                parts.append(L("по графику, включат %@", text.when(end, now: now)))
            }
            if since > oldSince { parts.append(L("был %@", PowerText.duration(since.timeIntervalSince(oldSince)))) }
            out.append(PowerNotice(kind: .lost, title: L("Свет пропал"), detail: parts.joined(separator: " · ")))
        }
        if power == .on, settings.back {
            var parts = [text.when(since, now: now)]
            if let next = PowerModel.nextOutage(schedule, after: now) { parts.append(L("следующее отключение %@", text.when(next.start, now: now))) }
            let title = since > oldSince ? L("Свет есть (не было %@)", PowerText.duration(since.timeIntervalSince(oldSince))) : L("Свет есть")
            out.append(PowerNotice(kind: .back, title: title, detail: parts.joined(separator: " · ")))
        }
    }

    private func silence(_ memory: inout PowerNoticeMemory, phase: PowerPhase, settings: PowerNoticeSettings, now: Date, into out: inout [PowerNotice]) {
        guard case let .unknown(reason) = phase, reason != .starting else { memory.silentSince = nil; return }
        let from = memory.silentSince ?? now
        memory.silentSince = from
        let key = "silent:\(Int(from.timeIntervalSince1970))"
        guard settings.silent, now.timeIntervalSince(from) >= Self.awayAfter, memory.shown[key] == nil else { return }
        memory.shown[key] = now
        out.append(PowerNotice(kind: .silent, title: L("Нет данных о свете"),
                               detail: reason == .stale ? L("Бот не проверяет свет 10 мин. Это ещё не значит, что света нет")
                                                   : L("Pi не отвечает 10 мин. Это ещё не значит, что света нет")))
    }

    private func warnings(_ memory: inout PowerNoticeMemory, phase: PowerPhase, schedule: PowerSchedule, settings: PowerNoticeSettings,
                          now: Date, into out: inout [PowerNotice]) {
        // Без связи предупреждения считаются из сохранённого графика, с пометкой.
        var unsure = ""
        if case .unknown = phase { unsure = " · " + L("по сохранённому графику") }
        if settings.soon, !phase.isOff, let next = PowerModel.nextOutage(schedule, after: now) {
            let left = next.start.timeIntervalSince(now), key = "soon:\(Int(next.start.timeIntervalSince1970))"
            if left <= TimeInterval(settings.soonMinutes * 60), memory.shown[key] == nil {
                memory.shown[key] = now
                out.append(PowerNotice(kind: .soon, title: L("Через %@ отключение по графику", PowerText.duration(left)),
                                       detail: text.span(next) + unsure))
            }
        }
        if settings.returnSoon, phase.isOff, let end = PowerModel.currentOutage(schedule, at: now)?.end {
            let left = end.timeIntervalSince(now), key = "return:\(Int(end.timeIntervalSince1970))"
            if left <= 15 * 60, memory.shown[key] == nil {
                memory.shown[key] = now
                out.append(PowerNotice(kind: .soon, title: L("Через %@ должны дать свет", PowerText.duration(left)), detail: L("по графику %@", text.when(end, now: now))))
            }
        }
        if settings.morning, text.calendar.component(.hour, from: now) >= 7, memory.morning.map({ !text.calendar.isDate($0, inSameDayAs: now) }) ?? true {
            let today = PowerModel.day(now, calendar: text.calendar)
            if PowerModel.isPublished(schedule, day: today) {
                memory.morning = now
                let list = PowerModel.outages(schedule, in: today)
                out.append(PowerNotice(kind: .schedule, title: list.isEmpty ? L("На сегодня отключений нет") : L("График на сегодня"),
                                       detail: list.map(text.span).joined(separator: " · ")))
            }
        }
    }

    private func changes(_ memory: inout PowerNoticeMemory, schedule: PowerSchedule, settings: PowerNoticeSettings, now: Date, into out: inout [PowerNotice]) {
        if schedule.emergency {
            if memory.shown["emergency"] == nil, settings.schedule {
                memory.shown["emergency"] = now
                out.append(PowerNotice(kind: .schedule, title: L("Аварийные отключения"), detail: L("График не действует")))
            }
        } else {
            memory.shown["emergency"] = nil
        }
        var plan: [String: [Date]] = [:]
        for day in schedule.days where day.status == "applies" {
            let interval = DateInterval(start: day.dayStart, duration: 86_400)
            plan[day.date] = schedule.outages.flatMap { span -> [Date] in
                guard let end = span.end, span.start < interval.end, end > interval.start else { return [] }
                return [max(span.start, interval.start), min(end, interval.end)]
            }
        }
        let old = memory.plan
        memory.plan = plan
        guard settings.schedule, !old.isEmpty else { return }
        for day in schedule.days.sorted(by: { $0.date < $1.date }) where day.dayStart.addingTimeInterval(86_400) > now {
            guard let fresh = plan[day.date] else { continue }
            let list = { (dates: [Date]) in
                dates.isEmpty ? L("нет отключений") : stride(from: 0, to: dates.count - 1, by: 2)
                    .map { text.span(PowerSpan(start: dates[$0], end: dates[$0 + 1])) }.joined(separator: ", ")
            }
            // Сутки дома начинаются у Mac в другой час: называем по их середине.
            let middle = day.dayStart.addingTimeInterval(43_200)
            let today = text.calendar.isDate(middle, inSameDayAs: now) || middle < now
            if let before = old[day.date] {
                if before != fresh {
                    out.append(PowerNotice(kind: .schedule, title: today ? L("График на сегодня изменился") : L("График на завтра изменился"), detail: L("Было %@, стало %@", list(before), list(fresh))))
                }
            } else if !today {
                out.append(PowerNotice(kind: .schedule, title: L("Появился график на завтра"), detail: list(fresh)))
            }
        }
    }
}
