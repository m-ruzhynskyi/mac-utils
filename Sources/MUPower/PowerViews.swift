import SwiftUI
import MUDesign
import MUL10n

/// Раздел «Свет дома» компактной панели (макет `power-mockup.html`).
package struct PowerSectionView: View {
    @ObservedObject private var service: PowerService
    private let openSettings: () -> Void
    @State private var day = 0
    @State private var weekOpen: Bool
    @State private var eventsOpen: Bool

    package init(service: PowerService, expanded: Bool = false, openSettings: @escaping () -> Void) {
        self.service = service
        self.openSettings = openSettings
        _weekOpen = State(initialValue: expanded)
        _eventsOpen = State(initialValue: expanded)
    }

    private var phase: PowerPhase { service.phase }
    private var text: PowerText { service.text }

    package var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if phase == .unconfigured {
                Card(style: .field) {
                    Text(L("Свет дома не настроен")).font(DS.Font.bodyStrong).foregroundStyle(.dsText)
                    Text(L("Нужны адрес Pi с power-bot в Tailscale и токен.")).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                    Button(L("Настроить…"), action: openSettings).buttonStyle(.graphite(.primary, size: .compact))
                }
            } else {
                stateCard
                boxes
                if let schedule = service.schedule { graph(schedule) }
                if let history = service.history { week(history) }
            }
            if let ups = service.ups { upsCard(ups) }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            GroupLabel(service.schedule?.group.map { L("Свет дома · %@", $0) } ?? L("Свет дома"))
            Spacer(minLength: 0)
            if let pill { Pill(pill.0, pill.1) }
            Button(L("Настройки…"), action: openSettings).buttonStyle(.graphite(.ghost, size: .compact))
        }
    }

    private var pill: (DS.Tone, String)? {
        switch phase {
        case .unconfigured: return nil
        case .connecting: return (.neutral, L("Проверяю"))
        case .on:
            // Не зависит от того, показывается ли подпись у значка.
            let soon = TimeInterval(PowerPrefs.notices(in: service.defaults).soonMinutes * 60)
            if let next = PowerModel.nextOutage(service.schedule, after: service.now), next.start.timeIntervalSince(service.now) <= soon {
                return (.warning, L("Через %@", PowerText.duration(next.start.timeIntervalSince(service.now))))
            }
            return (.success, L("Есть"))
        case .off: return (.danger, L("Нет света"))
        case .unknown(.piSilent): return (.neutral, L("Нет связи"))
        case .unknown: return (.neutral, L("Неясно"))
        }
    }

    private var stateCard: some View {
        let symbol: String, tile: RowTile.Kind
        switch phase {
        case .on: symbol = "lightbulb.fill"; tile = .accent
        case .off: symbol = "bolt.slash.fill"; tile = .record
        default: symbol = "questionmark"; tile = .neutral
        }
        return ListCard(style: .field) {
            Row(text.title(phase, now: service.now), subtitle: text.subtitle(phase, reading: service.reading, now: service.now),
                systemImage: symbol, tile: tile) { EmptyView() }
        }
    }

    @ViewBuilder private var boxes: some View {
        let items = boxItems
        if !items.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                ForEach(items, id: \.0) { item in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.0).font(DS.Font.manrope(11, .bold, relativeTo: .caption)).foregroundStyle(.dsMute)
                        Text(item.1).font(DS.Font.manrope(15, .heavy, relativeTo: .body)).foregroundStyle(.dsText)
                        Text(item.2).font(DS.Font.manrope(11, .semibold, relativeTo: .caption)).foregroundStyle(.dsMute)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(Color.dsField, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                    .accessibilityElement(children: .combine)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var boxItems: [(String, String, String)] {
        let now = service.now
        var items: [(String, String, String)] = []
        let current = PowerModel.currentOutage(service.schedule, at: now)
        let next = PowerModel.nextOutage(service.schedule, after: now)
        if phase.isOff, let end = current?.end ?? service.reading?.status.next.flatMap({ $0.type == "on" ? $0.at : nil }) {
            items.append((L("Свет будет"), L("через %@", PowerText.duration(end.timeIntervalSince(now))), L("%@ по графику", text.when(end, now: now))))
        }
        if let next {
            var note = next.end.map { L("до %@", text.clock($0)) } ?? L("по графику")
            if case .on = phase { note = L("через %@", PowerText.duration(next.start.timeIntervalSince(now))) + " · \(note)" }
            if case .unknown = phase { note = L("по сохранённому графику") }
            items.append((L("Следующее отключение"), text.whenCompact(next.start, now: now), note))
        }
        if items.count < 2, let history = service.history,
           let off = PowerModel.offTime(history, in: PowerModel.day(now, calendar: service.calendar),
                                        now: phaseIsUnknown ? service.reading?.receivedAt ?? now : now) {
            var note = L("по данным бота")
            // Без связи — это счёт на момент последнего ответа.
            if case .unknown = phase, let heard = service.reading?.receivedAt { note = L("на %@", text.clock(heard)) }
            items.append((L("Сегодня без света"), off < 60 ? L("%lld мин", 0) : PowerText.duration(off), note))
        }
        return Array(items.prefix(2))
    }

    private var phaseIsUnknown: Bool { if case .unknown = phase { return true }; return false }

    private func graph(_ schedule: PowerSchedule) -> some View {
        let date = service.calendar.date(byAdding: .day, value: day, to: service.now) ?? service.now
        let interval = PowerModel.day(date, calendar: service.calendar)
        let list = PowerModel.outages(schedule, in: interval)
        let published = PowerModel.isPublished(schedule, day: interval)
        let nowAt = service.now.timeIntervalSince(interval.start) / interval.duration
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                GroupLabel(L("График"))
                Spacer(minLength: 0)
                Chip(L("Сегодня"), selected: day == 0) { day = 0 }
                Chip(L("Завтра"), selected: day == 1) { day = 1 }
            }
            if schedule.emergency {
                Text(L("Аварийные отключения — график не действует")).font(DS.Font.rowSub).foregroundStyle(.dsText)
            }
            lane(L("план")) {
                PowerTrack(base: published ? Color.dsAcc.opacity(0.55) : Color.dsField,
                           off: PowerModel.segments(list, in: interval, now: service.now), unknown: published || !list.isEmpty ? [] : [.init(from: 0, to: 1)],
                           now: day == 0 ? nowAt : nil, height: 18)
            }
            .accessibilityLabel(list.isEmpty ? L("Отключений нет") : L("Отключения: %@", list.map(text.span).joined(separator: ", ")))
            if day == 0, let history = service.history { fact(history, in: interval, now: nowAt) }
            HStack(spacing: 8) {
                laneLabel(nil)  // пустое место шириной подписей дорожек: часы — под дорожками
                HStack {
                    ForEach(["00", "06", "12", "18", "24"], id: \.self) { hour in
                        Text(hour)
                        if hour != "24" { Spacer(minLength: 0) }
                    }
                }
                .font(DS.Font.manrope(10, .semibold, relativeTo: .caption2)).foregroundStyle(.dsMute)
            }
            .accessibilityHidden(true)
            Text(!published && list.isEmpty ? L("График ещё не опубликован")
                 : list.isEmpty ? L("Отключений по графику нет") : L("Отключения: %@", list.map { Self.unbroken(text.span($0)) }.joined(separator: " · ")))
                .font(DS.Font.rowSub).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Что было на самом деле. После последнего ответа Pi и до начала наблюдения — «нет данных».
    private func fact(_ history: PowerHistory, in interval: DateInterval, now: Double) -> some View {
        let until: Date = service.reading.map { min($0.receivedAt, service.now) } ?? interval.start
        let part = { (date: Date) in max(0, min(1, date.timeIntervalSince(interval.start) / interval.duration)) }
        let unknown = PowerModel.segments(history.gaps, in: interval, now: service.now)
            + [PowerModel.Segment(from: 0, to: part(history.trackingSince)), PowerModel.Segment(from: part(until), to: 1)]
        return lane(L("факт")) {
            PowerTrack(base: Color.dsAcc.opacity(0.55), off: PowerModel.segments(history.outages, in: interval, now: until),
                       unknown: unknown, now: now, height: 8)
        }
        .accessibilityHidden(true)
    }

    /// «22:00–00:00» не переносится по тире.
    private static func unbroken(_ span: String) -> String { span.replacingOccurrences(of: "–", with: "\u{2060}–\u{2060}") }

    private func lane<V: View>(_ title: String, @ViewBuilder track: () -> V) -> some View {
        HStack(spacing: 8) {
            laneLabel(title)
            track()
        }
    }

    /// Подпись дорожки. Ширина — по самой длинной из подписей на выбранном языке, общая для всех строк.
    private func laneLabel(_ title: String?) -> some View {
        ZStack(alignment: .leading) {
            Text(L("план")).hidden()
            Text(L("факт")).hidden()
            if let title { Text(title) }
        }
        .font(DS.Font.manrope(11, .bold, relativeTo: .caption)).foregroundStyle(.dsMute)
        .fixedSize()
        .frame(minWidth: 32, alignment: .leading)
    }

    private func week(_ history: PowerHistory) -> some View {
        let days = PowerModel.week(history, now: service.now, calendar: service.calendar)
        let total = days.compactMap(\.off).reduce(0, +)
        return disclosure(L("7 дней · без света %@ ч", PowerText.hours(total)), open: $weekOpen) {
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(days, id: \.date) { item in
                    VStack(spacing: 3) {
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(item.off == nil ? Color.dsOff : Color.dsField)
                            if let off = item.off, off > 0 {
                                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.dsRec)
                                    .frame(height: max(2, 44 * min(1, off / (12 * 3_600))))
                            }
                        }
                        .frame(height: 44)
                        Text(item.off.map(PowerText.hours) ?? "—")
                        Text(service.calendar.isDate(item.date, inSameDayAs: service.now) ? L("сег.") : text.weekday(item.date))
                    }
                    .font(DS.Font.manrope(10.5, .semibold, relativeTo: .caption2)).foregroundStyle(.dsMute)
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(text.weekday(item.date)): " + (item.off.map { L("без света %@ часов", PowerText.hours($0)) } ?? L("нет данных")))
                }
            }
        }
    }

    private func upsCard(_ ups: PowerUPS) -> some View {
        Card(style: .field) {
            HStack(spacing: 10) {
                RowTile(systemImage: ups.onBattery == nil ? "pc" : "minus.plus.batteryblock", kind: ups.onBattery == true ? .record : .neutral)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("ДБЖ · %@", ups.title)).font(DS.Font.bodyStrong).foregroundStyle(.dsText)
                    Text(ups.subtitle).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            if let percent = ups.percent, ups.onBattery != nil { ProgressBar(value: Double(percent) / 100) }
            if !service.upsLog.events.isEmpty {
                disclosure(L("События"), open: $eventsOpen) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(service.upsLog.events, id: \.at) { event in
                            Text("\(text.whenCompact(event.at, now: service.now)) — \(event.text)")
                        }
                    }
                    .font(DS.Font.rowSub).foregroundStyle(.dsMute)
                }
            }
            HStack {
                Text(L("Роутер на ДБЖ")).foregroundStyle(.dsMute)
                Spacer(minLength: 0)
                // Только «в сети / нет»: заряда роутерного ДБЖ бот не знает.
                Text(routerText).foregroundStyle(.dsText)
            }
            .font(DS.Font.rowSub)
        }
    }

    private var routerText: String {
        if case .unknown = phase { return L("неизвестно") }
        switch service.reading?.status.routerOnline {
        case .some(true): return L("в сети")
        case .some(false): return L("не в сети")
        case .none: return L("неизвестно")
        }
    }

    private func disclosure<V: View>(_ title: String, open: Binding<Bool>, @ViewBuilder content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.wrappedValue.toggle() } label: {
                HStack {
                    Text(title)
                    Spacer(minLength: 0)
                    Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right")
                }
                .font(DS.Font.manrope(12, .bold, relativeTo: .caption)).foregroundStyle(.dsMute)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open.wrappedValue ? L("раскрыто") : L("свёрнуто"))
            if open.wrappedValue { content() }
        }
    }
}

/// Полоса суток: отключения красным, «нет данных» серым, отметка «сейчас».
struct PowerTrack: View {
    let base: Color
    let off: [PowerModel.Segment]
    let unknown: [PowerModel.Segment]
    let now: Double?
    let height: CGFloat

    var body: some View {
        Canvas { context, size in
            func rect(_ s: PowerModel.Segment) -> Path {
                Path(CGRect(x: s.from * size.width, y: 0, width: max(0, s.to - s.from) * size.width, height: size.height))
            }
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(base))
            off.forEach { context.fill(rect($0), with: .color(.dsRec)) }
            unknown.forEach { context.fill(rect($0), with: .color(.dsOff)) }
            if let now, now >= 0, now <= 1 {
                context.fill(Path(CGRect(x: min(size.width - 2, now * size.width), y: 0, width: 2, height: size.height)), with: .color(.dsText))
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: height / 3, style: .continuous))
    }
}
