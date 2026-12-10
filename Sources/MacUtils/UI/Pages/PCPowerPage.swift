import SwiftUI
import MUCore
import MUDesign
import MUPCPower

// MARK: - Windows-ПК → ДБЖ на ПК (MOON-7)

/// Строка «ДБЖ на ПК» на странице «Windows-ПК»: состояние одной строкой, «Подробнее» открывает подстраницу.
struct PCPowerRow: View {
    @ObservedObject private var service = PCPowerService.shared
    let open: () -> Void

    var body: some View {
        ListCard {
            Row(L("ДБЖ на ПК"), subtitle: PCPowerCopy.rowSubtitle(service.snapshot, last: service.last, now: service.now), systemImage: "minus.plus.batteryblock") {
                Button(L("Подробнее")) { open() }
                    .buttonStyle(.graphite(.secondary, size: .compact))
            }
        }
    }
}

/// Подстраница «ДБЖ на ПК» (макет `PowerSettings.dc.html`): состояние, окно «Пропал свет», уведомления — только показ.
/// ПК при пропаже света выключает приложение ДБЖ (ViewPower) по своим настройкам; Mac им не управляет.
struct PCPowerPage: View {
    let back: () -> Void
    @ObservedObject private var service = PCPowerService.shared
    @AppStorage(Pref.pcPowerPanel) private var panel = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.section) {
                Button { back() } label: { Label(SettingsSection.pc.title, systemImage: "chevron.left") }
                    .buttonStyle(.graphite(.ghost, size: .compact))
                HStack(alignment: .top, spacing: 14) {
                    HeaderTile(systemImage: "minus.plus.batteryblock")
                    VStack(alignment: .leading, spacing: DS.Space.xxs) {
                        Text(L("ДБЖ на ПК"))
                            .font(DS.Font.display)
                            .tracking(DS.Font.tracking(-0.02, size: 26))
                            .foregroundStyle(.dsText)
                            .accessibilityAddTraits(.isHeader)
                        Text(L("ПК при пропаже света выключает приложение ДБЖ (ViewPower) по своим настройкам. Здесь — состояние ДБЖ и уведомления."))
                            .font(DS.Font.body)
                            .foregroundStyle(.dsMute)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ListCard {
                    Row(PCPowerCopy.stateTitle(service.snapshot, last: service.last, now: service.now),
                        subtitle: PCPowerCopy.stateSubtitle(service.snapshot, last: service.last),
                        systemImage: "minus.plus.batteryblock", tile: service.snapshot.map { UPSPhase.of($0.reading).isOutage } == true ? .record : .accent) {
                        EmptyView()
                    }
                }
                GroupLabel(L("Когда пропал свет"))
                ListCard {
                    ToggleRow(L("Окно «Пропал свет» на Mac"), subtitle: L("Время без света и заряд ДБЖ, поверх всех окон"),
                              systemImage: "bolt.slash", isOn: $panel)
                    Row(L("Уведомления"), subtitle: L("«ПК на батарее», «ПК не на связи — вероятно, выключился», «Свет вернулся» — окнами Mac Utils, без звука"),
                        systemImage: "bell.slash") { EmptyView() }
                }
                Footnote(L("В розетки ДБЖ — системный блок и роутер: без роутера окно на Mac не придёт. Монитор в ДБЖ не включать — ест минуты, для стрима не нужен."))
            }
            .padding(.vertical, DS.Space.pageVertical)
            .padding(.horizontal, DS.Space.pageHorizontal)
            .frame(maxWidth: DS.Size.contentMaxWidth + 2 * DS.Space.pageHorizontal, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color.dsBg)
        .onChange(of: panel) { _ in service.panelSettingChanged() }
    }
}

/// Подписи страницы ДБЖ (чистые функции — тесты).
enum PCPowerCopy {
    static func rowSubtitle(_ s: UPSSnapshot?, last: UPSLast? = nil, now: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        guard let s else {
            guard let last else { return L("Состояние ДБЖ — когда ПК связан и на связи. Уведомления о пропаже света") }
            return UPSText.offline(last, now: now, calendar: calendar)
        }
        guard let summary = UPSText.summary(s, now: now) else { return L("%@ на ПК не видит ДБЖ", PCAppName.current) }
        return "\(s.pcName): \(summary)"
    }

    static func stateTitle(_ s: UPSSnapshot?, last: UPSLast? = nil, now: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        guard let s else {
            guard let last else { return L("Нет связи с ПК") }
            return UPSText.offline(last, now: now, calendar: calendar)
        }
        guard let summary = UPSText.summary(s, now: now) else { return L("ДБЖ не найден") }
        return "\(s.pcName): \(summary)"
    }

    static func stateSubtitle(_ s: UPSSnapshot?, last: UPSLast? = nil) -> String {
        guard let s else {
            return last == nil ? L("Состояние ДБЖ приходит по MU Link от %@ — свяжите ПК выше", PCAppName.current)
                : L("Состояние обновится, когда ПК вернётся в сеть")
        }
        if s.reading.source == .unknown {
            return L("Share не нашёл ДБЖ: кабель данных USB-B → USB-A напрямую, ViewPower или NUT на ПК")
        }
        var parts = [UPSText.via(s.reading.via)]
        let charge = UPSText.chargeTile(s.reading)
        parts.append(s.reading.percent == nil ? L("заряд ДБЖ не сообщает — считаем время на батарее") : L("заряд %@", charge.value))
        return parts.joined(separator: " · ")
    }
}
