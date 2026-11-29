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
            Row("ДБЖ на ПК", subtitle: PCPowerCopy.rowSubtitle(service.snapshot, now: service.now), systemImage: "minus.plus.batteryblock") {
                Button("Подробнее") { open() }
                    .buttonStyle(.graphite(.secondary, size: .compact))
            }
        }
    }
}

/// Подстраница «ДБЖ на ПК» (макет `PowerSettings.dc.html`): состояние, кто выключает ПК, окно «Пропал свет».
/// Настройки автовыключения — на самом ПК (Mac Utils Share / ViewPower): защита ПК от Mac не зависит.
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
                        Text("ДБЖ на ПК")
                            .font(DS.Font.display)
                            .tracking(DS.Font.tracking(-0.02, size: 26))
                            .foregroundStyle(.dsText)
                            .accessibilityAddTraits(.isHeader)
                        Text("ПК защищает себя сам — ViewPower или Mac Utils Share выключают его на батарее, даже без Mac. Здесь — уведомления и кнопка.")
                            .font(DS.Font.body)
                            .foregroundStyle(.dsMute)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ListCard {
                    Row(PCPowerCopy.stateTitle(service.snapshot, now: service.now), subtitle: PCPowerCopy.stateSubtitle(service.snapshot),
                        systemImage: "minus.plus.batteryblock", tile: service.snapshot.map { UPSPhase.of($0.reading).isOutage } == true ? .record : .accent) {
                        EmptyView()
                    }
                    if let s = service.snapshot, UPSPhase.of(s.reading) != .unknown {
                        Row(PCPowerCopy.guardTitle(s.reading), subtitle: PCPowerCopy.guardSubtitle(s.reading), systemImage: "power") { EmptyView() }
                    }
                }
                GroupLabel("Когда пропал свет")
                ListCard {
                    ToggleRow("Окно «Пропал свет» на Mac", subtitle: "Время без света, кто выключит ПК и «Выключить ПК сейчас» с подтверждением",
                              systemImage: "bolt.slash", isOn: $panel)
                    Row("Уведомления", subtitle: "«ПК на батарее», «ПК выключится через …», «Свет вернулся» — окнами Mac Utils, без звука",
                        systemImage: "bell.slash") { EmptyView() }
                    Row("Выключить ПК сейчас", subtitle: PCPowerCopy.shutdownSubtitle(service.snapshot), systemImage: "power") { EmptyView() }
                }
                Footnote("В розетки ДБЖ — системный блок и роутер: без роутера окно на Mac не придёт (ПК всё равно выключится сам). Монитор в ДБЖ не включать — ест минуты, для стрима не нужен.")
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
    static func rowSubtitle(_ s: UPSSnapshot?, now: Date) -> String {
        guard let s else { return "Состояние ДБЖ — когда ПК связан и на связи. Уведомления о пропаже света, «Выключить ПК сейчас»" }
        guard let summary = UPSText.summary(s, now: now) else { return "Mac Utils Share на ПК не видит ДБЖ" }
        return "\(s.pcName): \(summary)"
    }

    static func stateTitle(_ s: UPSSnapshot?, now: Date) -> String {
        guard let s else { return "Нет связи с ПК" }
        guard let summary = UPSText.summary(s, now: now) else { return "ДБЖ не найден" }
        return "\(s.pcName): \(summary)"
    }

    static func stateSubtitle(_ s: UPSSnapshot?) -> String {
        guard let s else { return "Состояние ДБЖ приходит по MU Link от Mac Utils Share — свяжите ПК выше" }
        if s.reading.source == .unknown {
            return "Share не нашёл ДБЖ: кабель данных USB-B → USB-A напрямую, ViewPower или NUT на ПК"
        }
        var parts = [UPSText.via(s.reading.via)]
        let charge = UPSText.chargeTile(s.reading)
        parts.append(s.reading.percent == nil ? "заряд ДБЖ не сообщает — считаем время на батарее" : "заряд \(charge.value)")
        return parts.joined(separator: " · ")
    }

    static func guardTitle(_ r: UPSReading) -> String {
        switch r.shutdownBy {
        case .viewpower: return "ПК выключает ViewPower"
        case .share: return "ПК выключает Mac Utils Share"
        case .off: return "Автовыключение на ПК выключено"
        case nil: return "Кто выключает ПК — неизвестно"
        }
    }

    static func guardSubtitle(_ r: UPSReading) -> String {
        switch r.shutdownBy {
        case .viewpower: return "ViewPower установлен и запущен — автовыключение Share выключено, Share только показывает состояние"
        case .share: return "Сам ПК, без Mac: через 3 мин на батарее (порог — в Mac Utils Share на ПК), только выключение"
        case .off: return "Включите автовыключение в Mac Utils Share на ПК"
        case nil: return "Mac Utils Share на ПК старый — обновите его"
        }
    }

    static func shutdownSubtitle(_ s: UPSSnapshot?) -> String {
        guard let s else { return "Только для связанного ПК на связи" }
        return s.canShutdown ? "Только связанный ПК, с подтверждением; на ПК окно «Выключение через 60 с — Отменить»"
                             : "Mac Utils Share на ПК не умеет выключать по команде — обновите его"
    }
}
