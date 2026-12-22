import MUDesign
import SwiftUI

/// Строка состояния ПК, которую даёт приложение (вкладка «ПК», winapp-hidden-1212): у ПК из Moonlight — монитор Moonlight
/// (пинг, Tailscale, «похоже, нет света») вместо строк MU Link, чтобы у ПК было одно состояние, а не два раздела.
package struct PCRemoteMenuStatus: Equatable, Sendable {
    package enum Tone: Sendable { case ok, warn, mute }
    package var headline: String
    package var detail: String
    package var tone: Tone
    /// Точка «в сети».
    package var reachable: Bool

    package init(headline: String, detail: String, tone: Tone, reachable: Bool) {
        self.headline = headline
        self.detail = detail
        self.tone = tone
        self.reachable = reachable
    }
}

/// Меню значка ПК (макет «f) Mac»): строка на каждый ПК — точка «в сети», имя, ⌃⌥⌘R у первого, две строки состояния,
/// «Буфер — через RDP» и «Подключиться» с выбором экрана. Вкладка «ПК» (winapp-hidden-1212): без заголовка раздела,
/// состояние и кнопка Moonlight у ПК из Moonlight — от приложения (`status`, `extra`), в меню экрана — «Без окна Windows App».
package struct PCRemoteMenuSection: View {
    @ObservedObject private var model: PCRemoteModel
    private let now: () -> Date
    private let willConnect: () -> Void
    private let showsTitle: Bool
    private let status: (PCRemoteInfo) -> PCRemoteMenuStatus?
    private let extra: (PCRemoteInfo) -> AnyView?
    private let hidesWindowsApp: Binding<Bool>?
    private let showsWake: Bool

    /// `willConnect` — перед «Подключиться» (меню закрывается, Windows App выходит вперёд).
    package init(model: PCRemoteModel, now: @escaping () -> Date = Date.init, willConnect: @escaping () -> Void = {},
                 showsTitle: Bool = true, status: @escaping (PCRemoteInfo) -> PCRemoteMenuStatus? = { _ in nil },
                 extra: @escaping (PCRemoteInfo) -> AnyView? = { _ in nil }, hidesWindowsApp: Binding<Bool>? = nil,
                 showsWake: Bool = false) {
        self.model = model
        self.now = now
        self.willConnect = willConnect
        self.showsTitle = showsTitle
        self.status = status
        self.extra = extra
        self.hidesWindowsApp = hidesWindowsApp
        self.showsWake = showsWake
    }

    /// «Рабочий стол» в строке — главная кнопка, а «Подключиться» по RDP — второстепенная: у ПК есть кнопка рабочего
    /// стола, а порт RDP не отвечает (pc-row-desk-1221). Не проверяли ещё — как раньше, RDP главная.
    package static func desktopLeads(_ pc: PCRemoteInfo, hasDesktop: Bool) -> Bool { hasDesktop && pc.rdpPort == false }

    /// Строка «Разбудить» под ПК: включена в Параметрах («Показывать «Разбудить»») и ПК её предлагает (не в сети, связан).
    package static func wakeVisible(_ pc: PCRemoteInfo, enabled: Bool) -> Bool { enabled && pc.showsWake && pc.wake != nil }

    package var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if showsTitle { GroupLabel(L("Windows-ПК")) }
            VStack(spacing: 0) {
                ForEach(Array(model.pcs.enumerated()), id: \.element.id) { index, pc in
                    if index > 0 { Rectangle().fill(Color.dsLine).frame(height: 1).accessibilityHidden(true) }
                    let desktop = extra(pc)
                    PCRemoteMenuRow(pc: pc, keys: index == 0 && pc.host != nil ? model.hotKeyKeys() : [],
                                    preset: model.preset(for: pc.id), now: now(), status: status(pc), extra: desktop,
                                    desktopLeads: Self.desktopLeads(pc, hasDesktop: desktop != nil),
                                    hidesWindowsApp: hidesWindowsApp, showsWake: Self.wakeVisible(pc, enabled: showsWake),
                                    wake: { model.wake(pc.id) },
                                    power: { model.power(pc.id, $0, $1) }, lock: { model.lock(pc.id) },
                                    dismissPower: { model.dismissPower(pc.id) }) { preset in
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
    var extra: AnyView?
    /// RDP недоступен — «Рабочий стол» первой и главной, «Подключиться» второстепенная.
    var desktopLeads = false
    var hidesWindowsApp: Binding<Bool>?
    let showsWake: Bool
    let wake: () -> Void
    var power: (PCPowerAction, Bool) -> Void = { _, _ in }
    var lock: () -> Void = {}
    var dismissPower: () -> Void = {}
    let connect: (RDPPreset?) -> Void
    /// Подтверждение «Перезагрузить / Выключить» прямо в строке (не системное окно): что и принудительно ли.
    @State private var confirming: Confirm?

    struct Confirm: Equatable { var action: PCPowerAction; var force: Bool }

    /// После команды питания строка — про неё, а не от монитора Moonlight («похоже, нет света» — по нашей же команде).
    private var status: PCRemoteMenuStatus? { pc.powerState == nil ? statusOverride : nil }
    private var statusOverride: PCRemoteMenuStatus?

    init(pc: PCRemoteInfo, keys: [String], preset: RDPPreset, now: Date, status: PCRemoteMenuStatus?, extra: AnyView?,
         desktopLeads: Bool, hidesWindowsApp: Binding<Bool>?, showsWake: Bool, wake: @escaping () -> Void, power: @escaping (PCPowerAction, Bool) -> Void,
         lock: @escaping () -> Void, dismissPower: @escaping () -> Void, connect: @escaping (RDPPreset?) -> Void) {
        self.pc = pc; self.keys = keys; self.preset = preset; self.now = now; self.statusOverride = status; self.extra = extra
        self.desktopLeads = desktopLeads
        self.hidesWindowsApp = hidesWindowsApp; self.showsWake = showsWake; self.wake = wake; self.power = power; self.lock = lock
        self.dismissPower = dismissPower; self.connect = connect
    }

    private var reachable: Bool { status?.reachable ?? pc.isReachable }

    private var headlineColor: Color {
        if let s = pc.powerState {
            if PCPowerText.warns(s) { return Color(nsColor: DS.Palette.warn) }
            if case .back = s.phase { return .dsAccText }
            return .dsMute
        }
        switch status?.tone {
        case .ok?: return .dsAccText
        case .warn?: return Color(nsColor: DS.Palette.warn)
        case .mute?: return .dsMute
        case nil: return pc.isReachable ? .dsAccText : .dsMute
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: DS.Space.s) {
                Circle().fill(reachable ? Color.dsAccLine : Color.dsOff).frame(width: 9, height: 9).accessibilityHidden(true)
                Text(pc.name).font(DS.Font.bodyStrong).foregroundStyle(.dsText).lineLimit(1)
                Spacer(minLength: DS.Space.s)
                if let s = pc.powerState, let pill = PCPowerText.pill(s) { Pill(PCPowerText.warns(s) ? .warning : .neutral, pill) }
                if pc.clipboardViaRDP { Pill(.info, L("Буфер — через RDP")) }
                if !keys.isEmpty { Keycap(keys, compact: true) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.sentence(headline)).font(DS.Font.caption)
                    .foregroundStyle(headlineColor)
                    .fixedSize(horizontal: false, vertical: true)
                let detail = status?.detail ?? PCRemoteText.detail(pc, now: now)
                if !detail.isEmpty {
                    Text(detail).font(DS.Font.rowSub).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
                }
                if !pc.events.isEmpty { events }
            }
            .padding(.leading, 17)
            Group {
                if let extra, desktopLeads {
                    // RDP недоступен: «Рабочий стол» первой, RDP — следом (или строкой ниже, если не влезает).
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { extra; Spacer(minLength: 4); rdpControls }
                        VStack(alignment: .leading, spacing: 6) { extra; HStack(spacing: 6) { rdpControls } }
                    }
                } else if let extra {
                    // «Рабочий стол» — в той же строке, если влезает; иначе (длинный экран, узкая панель, uk) — строкой ниже.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { rdpControls; Spacer(minLength: 4); extra }
                        VStack(alignment: .leading, spacing: 6) { HStack(spacing: 6) { rdpControls }; extra }
                    }
                } else {
                    HStack(spacing: 6) { rdpControls }
                }
            }
            .padding(.leading, 17)
            .padding(.top, 2)
            if let s = pc.powerState, PCPowerText.offersKeep(s), confirming == nil { stuckRow(s) }
            if let confirming { confirmBox(confirming) }
            if showsWake, let state = pc.wake { wakeRow(state) }
        }
        .padding(.vertical, DS.Space.s)
        .accessibilityElement(children: .contain)
        // ПК пропал или команда ушла — открытое подтверждение уже ни к чему.
        .onChange(of: pc.powerSupport) { _, support in if support == nil { confirming = nil } }
    }

    /// Первая строка: после команды питания — про неё; иначе — монитор Moonlight или MU Link.
    private var headline: String {
        if let s = pc.powerState { return PCPowerText.line(s, appName: pc.appName) }
        return status?.headline ?? PCRemoteText.headline(pc, now: now)
    }

    /// Строка состояния с заглавной: «не в сети» рядом с «В сети» другого ПК (монитор Moonlight) — одним регистром.
    static func sentence(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// «Подключиться» и выбор экрана RDP (с «Без окна Windows App», если приложение дало настройку).
    @ViewBuilder private var rdpControls: some View {
        Button(L("Подключиться")) { connect(nil) }
            .buttonStyle(.graphite(pc.isReachable && !desktopLeads ? .primary : .secondary, size: .compact))
            .fixedSize()
            .disabled(pc.host == nil)
            .help(L("Открыть RDP в Windows App: %@", preset.title))
        Menu {
            ForEach(RDPPreset.allCases) { p in
                Button(p == preset ? "✓ \(p.title)" : p.title) { connect(p) }
            }
            if let hidesWindowsApp {
                Divider()
                // Та же настройка, что в Параметрах → «Windows-ПК» → «Windows App»; меню не подключает.
                Toggle(L("Без окна Windows App"), isOn: hidesWindowsApp)
            }
        } label: {
            Text(preset.title)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .font(DS.Font.rowSub)
        .disabled(pc.host == nil)
        .accessibilityLabel(L("Экран RDP"))
        if pc.powerSupport != nil { powerMenu }
    }

    /// ⏻: «Перезагрузить…», «Выключить…», «Сон», «Заблокировать». Старое приложение на ПК — серые с подсказкой.
    @ViewBuilder private var powerMenu: some View {
        let supported = pc.powerSupport == .supported
        let inFlight = pc.powerState?.inFlight ?? false
        Menu {
            ForEach(PCPowerAction.allCases, id: \.self) { action in
                Button(PCPowerText.menuTitle(action)) {
                    if PCPowerText.needsConfirmation(action) { confirming = Confirm(action: action, force: false) } else { power(action, false) }
                }
                .disabled(!supported || inFlight)
            }
            if !supported { Text(PCPowerText.needsUpdate(pc.appName)) }
            if pc.canLock {
                Divider()
                Button(PCPowerText.lockTitle) { lock() }
            }
        } label: {
            Image(systemName: "power")
        }
        .menuStyle(.borderlessButton).fixedSize()
        .disabled(!supported && !pc.canLock)
        .help(PCPowerText.menuLabel)
        .accessibilityLabel(PCPowerText.menuLabel)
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

    /// Подтверждение в строке ПК: последствия, главная кнопка (красная) и «Отмена». Return ничего не подтверждает, Esc — отмена.
    @ViewBuilder func confirmBox(_ c: Confirm) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: c.action == .restart ? "arrow.counterclockwise" : c.force ? "exclamationmark.triangle" : "power")
                    .foregroundStyle(Color(nsColor: DS.Palette.warn)).accessibilityHidden(true)
                Text(PCPowerText.confirmTitle(c.action, force: c.force, name: pc.name)).font(DS.Font.bodyStrong).foregroundStyle(.dsText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(PCPowerText.consequences(c.action, force: c.force, pc: pc, wakeShown: showsWake).enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: line.symbol).font(.system(size: 10, weight: .semibold)).frame(width: 13).accessibilityHidden(true)
                    Text(line.text).fixedSize(horizontal: false, vertical: true)
                }
                .font(DS.Font.rowSub)
                .foregroundStyle(line.warns ? Color(nsColor: DS.Palette.warn) : Color.dsMute)
            }
            HStack(spacing: 6) {
                Button(PCPowerText.confirmButton(c.action, force: c.force)) {
                    confirming = nil
                    power(c.action, c.force)
                }
                .buttonStyle(.graphite(.danger, size: .compact))
                Button(PCPowerText.cancel) { confirming = nil }
                    .buttonStyle(.graphite(.secondary, size: .compact))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.top, 2)
        }
        .padding(10)
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Color(nsColor: DS.Palette.warn).opacity(0.45), lineWidth: 1))
        .padding(.leading, 17)
        .padding(.top, 4)
        .accessibilityElement(children: .contain)
    }

    /// «Не выключился»: «Выключить принудительно…» (с ещё одним подтверждением) и «Оставить».
    @ViewBuilder func stuckRow(_ s: PCPowerState) -> some View {
        HStack(spacing: 6) {
            if PCPowerText.offersForce(s) {
                Button(PCPowerText.forceButton(s.action)) { confirming = Confirm(action: s.action, force: true) }
                    .buttonStyle(.graphite(.danger, size: .compact))
            }
            Button(PCPowerText.keep) { dismissPower() }
                .buttonStyle(.graphite(.secondary, size: .compact))
        }
        .padding(.leading, 17)
        .padding(.top, 2)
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
