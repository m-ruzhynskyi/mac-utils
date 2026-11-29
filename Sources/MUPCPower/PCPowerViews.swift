import SwiftUI
import MUCore
import MUDesign

/// Окно «Пропал свет» (макет «Пропал свет», `Power.dc.html`): время без света и заряд — только показ, без кнопок
/// выключения: ПК выключает приложение ДБЖ (ViewPower) по своим настройкам.
package struct PowerOutageView: View {
    @ObservedObject var service: PCPowerService

    package init(service: PCPowerService) {
        self.service = service
    }

    package var body: some View {
        Group {
            if let s = service.snapshot {
                PowerOutageCard(snapshot: s, now: service.now, dismiss: { service.dismissPanel() })
            }
        }
        .frame(width: 420)
    }
}

/// Содержимое окна без сервиса — для снимков и тестов.
package struct PowerOutageCard: View {
    let snapshot: UPSSnapshot
    let now: Date
    var dismiss: () -> Void = {}

    package init(snapshot: UPSSnapshot, now: Date, dismiss: @escaping () -> Void = {}) {
        self.snapshot = snapshot; self.now = now; self.dismiss = dismiss
    }

    private var warn: Color { Color(nsColor: DS.Palette.warn) }

    package var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "bolt.slash.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color(nsColor: DS.Palette.warnInk))
                    .frame(width: 46, height: 46)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(warn))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(UPSPhase.of(snapshot.reading) == .ac ? "Свет вернулся" : "Пропал свет")
                        .font(.system(size: 19, weight: .heavy)).foregroundStyle(.dsText).accessibilityAddTraits(.isHeader)
                    Text("\(snapshot.pcName) работает от ДБЖ — сохраните работу в стриме.")
                        .font(DS.Font.caption).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button { dismiss() } label: { Image(systemName: "minus") }
                    .buttonStyle(.graphite(.ghost, size: .compact))
                    .accessibilityLabel("Свернуть до следующей пропажи света")
                    .help("Свернуть до следующей пропажи света")
            }
            let charge = UPSText.chargeTile(snapshot.reading)
            HStack(spacing: 10) {
                tile(UPSText.onBattery(snapshot, now: now).map(UPSText.clock) ?? "—", "без света", mono: true)
                tile(charge.value, charge.caption, mono: true, accent: snapshot.reading.low)
            }
            Text("ПК при пропаже света выключает приложение ДБЖ (ViewPower) по своим настройкам.")
                .font(DS.Font.caption).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.dsPanel))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(warn, lineWidth: 2))
        .padding(8)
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
