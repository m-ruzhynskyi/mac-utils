import MUDesign
import SwiftUI

/// Меню значка ПК (макет «f) Mac»): строка на каждый ПК — точка «в сети», имя, ⌃⌥⌘R у первого, две строки состояния,
/// «Буфер — через RDP» и «Подключиться» с выбором экрана.
package struct PCRemoteMenuSection: View {
    @ObservedObject private var model: PCRemoteModel
    private let now: () -> Date
    private let willConnect: () -> Void

    /// `willConnect` — перед «Подключиться» (меню закрывается, Windows App выходит вперёд).
    package init(model: PCRemoteModel, now: @escaping () -> Date = Date.init, willConnect: @escaping () -> Void = {}) {
        self.model = model
        self.now = now
        self.willConnect = willConnect
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            GroupLabel(L("Windows-ПК"))
            VStack(spacing: 0) {
                ForEach(Array(model.pcs.enumerated()), id: \.element.id) { index, pc in
                    if index > 0 { Rectangle().fill(Color.dsLine).frame(height: 1).accessibilityHidden(true) }
                    PCRemoteMenuRow(pc: pc, keys: index == 0 && pc.host != nil ? model.hotKeyKeys() : [],
                                    preset: model.preset(for: pc.id), now: now(), wake: { model.wake(pc.id) }) { preset in
                        willConnect()
                        model.connect(pc.id, preset)
                    }
                }
            }
        }
    }
}

private struct PCRemoteMenuRow: View {
    let pc: PCRemoteInfo
    let keys: [String]
    let preset: RDPPreset
    let now: Date
    let wake: () -> Void
    let connect: (RDPPreset?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: DS.Space.s) {
                Circle().fill(pc.isReachable ? Color.dsAccLine : Color.dsOff).frame(width: 9, height: 9).accessibilityHidden(true)
                Text(pc.name).font(DS.Font.bodyStrong).foregroundStyle(.dsText).lineLimit(1)
                Spacer(minLength: DS.Space.s)
                if pc.clipboardViaRDP { Pill(.info, L("Буфер — через RDP")) }
                if !keys.isEmpty { Keycap(keys, compact: true) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(PCRemoteText.headline(pc, now: now)).font(DS.Font.caption)
                    .foregroundStyle(pc.isReachable ? Color.dsAccText : Color.dsMute)
                let detail = PCRemoteText.detail(pc, now: now)
                if !detail.isEmpty { Text(detail).font(DS.Font.rowSub).foregroundStyle(.dsMute) }
                if !pc.events.isEmpty { events }
            }
            .padding(.leading, 17)
            HStack(spacing: 6) {
                Button(L("Подключиться")) { connect(nil) }
                    .buttonStyle(.graphite(pc.isReachable ? .primary : .secondary, size: .compact))
                    .disabled(pc.host == nil)
                    .help(L("Открыть RDP в Windows App: %@", preset.title))
                Menu {
                    ForEach(RDPPreset.allCases) { p in
                        Button(p == preset ? "✓ \(p.title)" : p.title) { connect(p) }
                    }
                } label: {
                    Text(preset.title)
                }
                .menuStyle(.borderlessButton).fixedSize()
                .font(DS.Font.rowSub)
                .disabled(pc.host == nil)
                .accessibilityLabel(L("Экран RDP"))
            }
            .padding(.leading, 17)
            .padding(.top, 2)
            if pc.showsWake, let state = pc.wake { wakeRow(state) }
        }
        .padding(.vertical, DS.Space.s)
        .accessibilityElement(children: .contain)
    }
}

extension PCRemoteMenuRow {
    /// События ПК (до трёх за сутки): «Обновление поставлено…», «ДБЖ: пропал свет…», «RDP отключился…».
    var events: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(pc.events.enumerated()), id: \.offset) { _, e in
                HStack(spacing: 6) {
                    Image(systemName: Self.symbol(e.kind)).font(.system(size: 10, weight: .semibold)).frame(width: 13).accessibilityHidden(true)
                    Text(PCRemoteText.eventText(e)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(PCRemoteText.eventTime(e.at, now: now)).monospacedDigit()
                }
                .font(DS.Font.rowSub)
                .foregroundStyle(Self.warns(e.kind) ? Color(nsColor: DS.Palette.warn) : Color.dsMute)
            }
        }
        .padding(.top, 2)
    }

    static func symbol(_ kind: PCRemoteInfo.Event.Kind) -> String {
        switch kind {
        case .updated: return "arrow.triangle.2.circlepath"
        case .onBattery: return "bolt.slash"
        case .backOnAC: return "bolt"
        case .rdpDisconnected: return "display"
        }
    }

    static func warns(_ kind: PCRemoteInfo.Event.Kind) -> Bool {
        if case .onBattery = kind { return true }
        return false
    }

    /// «Разбудить» и почему нельзя (другая сеть, нет MAC-адреса) — прямо в меню.
    @ViewBuilder func wakeRow(_ state: PCRemoteInfo.Wake) -> some View {
        HStack(spacing: 6) {
            switch state {
            case .ready:
                Button(L("Разбудить")) { wake() }.buttonStyle(.graphite(.primary, size: .compact))
            case .waking:
                Button(L("Будим…")) {}.buttonStyle(.graphite(.secondary, size: .compact)).disabled(true)
            case .otherNetwork:
                Button(L("Разбудить")) {}.buttonStyle(.graphite(.secondary, size: .compact)).disabled(true)
            case .noAddress:
                EmptyView()
            }
            Text(PCRemoteText.wakeHint(state)).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 17)
        .padding(.top, 2)
    }
}

/// Блок «Компьютеры» страницы «Windows-ПК»: карточки ПК и «+ ПК», настройки выбранного (экран RDP, буфер),
/// ниже — `link(id)`: связь MU Link выбранного ПК (её рисует приложение — `LinkSettingsView`).
package struct PCRemoteSettingsView<LinkContent: View>: View {
    @ObservedObject private var model: PCRemoteModel
    private let fallbackID: String
    private let link: (String) -> LinkContent
    /// «Убрать» спрашивает второй раз прямо в строке: пара стирается, вернуть — только новым кодом с ПК.
    @State private var removing: String?

    /// `fallbackID` — чья связь видна, пока списка нет (функция «Windows-ПК» ещё не запущена): первый ПК.
    package init(model: PCRemoteModel, fallbackID: String, @ViewBuilder link: @escaping (String) -> LinkContent) {
        self.model = model
        self.fallbackID = fallbackID
        self.link = link
    }

    package var body: some View {
        if model.pcs.isEmpty {
            link(fallbackID)
        } else {
            list
        }
    }

    @ViewBuilder private var list: some View {
        GroupLabel(L("Компьютеры"))
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DS.Space.s) {
                ForEach(model.pcs) { pc in
                    PCCardButton(pc: pc, selected: pc.id == model.selected?.id) { model.selectedID = pc.id }
                }
                if model.canAdd() {
                    Button { if let id = model.addPC() { model.selectedID = id } } label: {
                        Text(L("+ ПК")).font(DS.Font.bodyStrong).foregroundStyle(.dsAccText)
                            .frame(width: 84, height: 44)
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.dsLine, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("Добавить ПК"))
                }
            }
            .padding(2)
        }
        if let pc = model.selected {
            ListCard {
                Row(L("Экран RDP"), subtitle: model.preset(for: pc.id).subtitle, systemImage: "display") {
                    Picker(L("Экран RDP"), selection: Binding(get: { model.preset(for: pc.id) },
                                                              set: { model.setPreset($0, for: pc.id) })) {
                        ForEach(RDPPreset.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    .graphitePicker()
                }
                Row(L("Подключиться"), subtitle: connectHint(pc), systemImage: "rectangle.connected.to.line.below") {
                    Button(L("Подключиться")) { model.connect(pc.id, nil) }
                        .buttonStyle(.graphite(.secondary, size: .compact))
                        .disabled(pc.host == nil)
                }
                Row(L("Буфер"), subtitle: L("Пока подключён RDP с этого Mac, буфер переносит RDP, а общий буфер MU Link на паузе"),
                    systemImage: "doc.on.clipboard") {
                    if pc.clipboardViaRDP { Pill(.info, L("через RDP")) }
                }
                if pc.id != model.pcs.first?.id {
                    if removing == pc.id {
                        Row(L("Убрать «%@»?", pc.name), subtitle: L("Связь с ПК на этом Mac забудется; вернуть — только новым кодом с ПК"),
                            systemImage: "exclamationmark.triangle") {
                            Button(L("Отмена")) { removing = nil }
                                .buttonStyle(.graphite(.secondary, size: .compact))
                            Button(L("Убрать")) {
                                removing = nil
                                model.removePC(pc.id)
                                model.selectedID = model.pcs.first?.id
                            }
                            .buttonStyle(.graphite(.danger, size: .compact))
                        }
                    } else {
                        Row(L("Убрать ПК из списка"), subtitle: L("Связь с ним на этом Mac забудется"), systemImage: "minus.circle") {
                            Button(L("Убрать")) { removing = pc.id }
                                .buttonStyle(.graphite(.danger, size: .compact))
                        }
                    }
                }
            }
            link(pc.id)
        }
    }

    private func connectHint(_ pc: PCRemoteInfo) -> String {
        let keys = model.hotKeyKeys().joined()
        if pc.id == model.primary?.id, !keys.isEmpty {
            return L("Windows App с выбранным экраном. Ещё — %@, меню ПК и «Поиск функций»", keys)
        }
        return L("Windows App с выбранным экраном. Ещё — меню ПК и «Поиск функций»")
    }
}

private struct PCCardButton: View {
    let pc: PCRemoteInfo
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(pc.isReachable ? Color.dsAccLine : Color.dsOff).frame(width: 7, height: 7)
                    Text(pc.name).font(DS.Font.bodyStrong).foregroundStyle(.dsText).lineLimit(1)
                }
                Text(subtitle).font(DS.Font.rowSub).foregroundStyle(.dsMute).lineLimit(1)
            }
            .padding(.horizontal, 11).padding(.vertical, 7)
            .frame(minWidth: 150, alignment: .leading)
            .background(Color.dsPanel, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(selected ? Color.dsAccLine : Color.dsLine, lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var subtitle: String {
        guard let host = pc.host, !host.isEmpty else { return L("не связан") }
        guard let app = pc.appName, !app.isEmpty else { return host }
        return "\(host) · \(app)"
    }
}
