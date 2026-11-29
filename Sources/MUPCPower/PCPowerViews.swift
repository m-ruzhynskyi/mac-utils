import SwiftUI
import MUCore
import MUDesign

/// Окно «Пропал свет» (макет «Пропал свет», `Power.dc.html`): время без света, кто выключит ПК, заряд,
/// «Выключить ПК сейчас» — только при связанном ПК, подтверждение здесь же, без системных диалогов.
package struct PowerOutageView: View {
    @ObservedObject var service: PCPowerService
    @State private var confirming: Bool

    package init(service: PCPowerService, confirming: Bool = false) {
        self.service = service
        _confirming = State(initialValue: confirming)
    }

    package var body: some View {
        Group {
            if let s = service.snapshot {
                PowerOutageCard(snapshot: s, now: service.now, confirming: $confirming, sending: service.sendingShutdown,
                                dismiss: { service.dismissPanel() }, confirm: { confirming = false; service.confirmShutdown() })
            }
        }
        .frame(width: 420)
    }
}

/// Содержимое окна без сервиса — для снимков и тестов.
package struct PowerOutageCard: View {
    let snapshot: UPSSnapshot
    let now: Date
    @Binding var confirming: Bool
    var sending = false
    var dismiss: () -> Void = {}
    var confirm: () -> Void = {}

    package init(snapshot: UPSSnapshot, now: Date, confirming: Binding<Bool>, sending: Bool = false,
                 dismiss: @escaping () -> Void = {}, confirm: @escaping () -> Void = {}) {
        self.snapshot = snapshot; self.now = now; _confirming = confirming; self.sending = sending
        self.dismiss = dismiss; self.confirm = confirm
    }

    private var warn: Color { Color(nsColor: DS.Palette.warn) }

    package var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if confirming { confirmBody } else { mainBody }
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.dsPanel))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(confirming ? Color.dsLine : warn, lineWidth: confirming ? 1 : 2))
        .padding(8)
    }

    private var title: String {
        switch UPSPhase.of(snapshot.reading) {
        case .shuttingDown: return "\(snapshot.pcName) выключается"
        case .ac: return "Свет вернулся"
        default: return "Пропал свет"
        }
    }

    private var subtitle: String {
        if snapshot.reading.shuttingDown { return "Windows выключается — несохранённое в стриме пропадёт." }
        switch snapshot.reading.shutdownBy {
        case .off: return "\(snapshot.pcName) работает от ДБЖ, автовыключение на ПК выключено. Сохраните работу в стриме."
        default: return "\(snapshot.pcName) работает от ДБЖ. Он выключится сам — сохраните работу в стриме."
        }
    }

    @ViewBuilder private var mainBody: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "bolt.slash.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Color(nsColor: DS.Palette.warnInk))
                .frame(width: 46, height: 46)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(warn))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 19, weight: .heavy)).foregroundStyle(.dsText).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(DS.Font.caption).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button { dismiss() } label: { Image(systemName: "minus") }
                .buttonStyle(.graphite(.ghost, size: .compact))
                .accessibilityLabel("Свернуть до следующей пропажи света")
                .help("Свернуть до следующей пропажи света")
        }
        let guardTile = UPSText.guardTile(snapshot, now: now)
        let charge = UPSText.chargeTile(snapshot.reading)
        HStack(spacing: 10) {
            tile(UPSText.onBattery(snapshot, now: now).map(UPSText.clock) ?? "—", "без света", mono: true)
            tile(guardTile.value, guardTile.caption, mono: snapshot.reading.shutdownBy == .share, accent: true)
            tile(charge.value, charge.caption, mono: true)
        }
        if snapshot.canShutdown {
            Button { confirming = true } label: { Text("Выключить ПК сейчас").frame(maxWidth: .infinity) }
                .buttonStyle(.graphite(.danger))
                .disabled(sending || snapshot.reading.shuttingDown)
        } else {
            Text(snapshot.online ? "Mac Utils Share на ПК не умеет выключать по команде — обновите его" : "Нет связи с ПК — выключить отсюда нельзя")
                .font(DS.Font.caption).foregroundStyle(.dsMute)
        }
        Text(footnote).font(DS.Font.caption).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
    }

    private var footnote: String {
        switch snapshot.reading.shutdownBy {
        case .viewpower: return "ViewPower запущен — выключает он, по своей настройке; Mac Utils не дублирует и его настройки не читает."
        case .share: return "Выключает Mac Utils Share на ПК — сам, даже без связи с Mac. Свет вернётся раньше — отсчёт отменится."
        case .off, nil: return "ДБЖ обычно держит 5–10 мин."
        }
    }

    @ViewBuilder private var confirmBody: some View {
        Text("Выключить \(snapshot.pcName) сейчас?").font(.system(size: 17, weight: .heavy)).foregroundStyle(.dsText)
            .accessibilityAddTraits(.isHeader)
        Text("Несохранённое в программах ПК пропадёт. На ПК появится окно «Выключение через 60 с — Отменить».")
            .font(DS.Font.body).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
            Spacer()
            Button("Отмена") { confirming = false }.buttonStyle(.graphite(.secondary)).keyboardShortcut(.cancelAction)
            Button("Выключить") { confirm() }.buttonStyle(.graphite(.danger))
        }
    }

    private func tile(_ value: String, _ caption: String, mono: Bool, accent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(mono ? .system(size: 22, weight: .bold, design: .monospaced) : .system(size: 17, weight: .heavy))
                .foregroundStyle(.dsText).lineLimit(1).minimumScaleFactor(0.7)
            Text(caption).font(DS.Font.caption).foregroundStyle(accent ? warn : .dsMute).lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(accent ? warn.opacity(0.14) : Color.dsField))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(accent ? warn : .clear, lineWidth: 1.5))
        .accessibilityElement(children: .combine)
    }
}
