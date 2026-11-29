import AppKit
import MUDesign
import SwiftUI

extension PCState {
    /// Тон значка состояния: зелёный — в сети, жёлтый — Sunshine не отвечает, серый — остальное.
    package var tone: DS.Tone {
        switch self {
        case .online: return .success
        case .sunshineDown: return .warning
        case .gone, .macOffline, .tailscaleOff, .checking, .noAddress: return .neutral
        }
    }

    /// «Подключить» имеет смысл: ПК в сети или ещё проверяем.
    package var canConnect: Bool { self == .online || self == .checking }
}

/// Действия, которые выполняет приложение (модуль ничего не запускает сам).
package struct PCStatusActions {
    package var connect: (MoonlightPreset) -> Void
    package var openSettings: () -> Void
    /// Главная кнопка: «Подключить в Moonlight» или «Рабочий стол ПК» (MOON-6) и её сочетание.
    package var connectTitle: String
    package var connectKey: String?
    /// «Пресеты…» в настройках: nil — свой лист «Пресеты Moonlight».
    package var openPresets: (() -> Void)?

    package init(connect: @escaping (MoonlightPreset) -> Void, openSettings: @escaping () -> Void,
                 connectTitle: String = "Подключить в Moonlight", connectKey: String? = nil, openPresets: (() -> Void)? = nil) {
        self.connect = connect
        self.openSettings = openSettings
        self.connectTitle = connectTitle
        self.connectKey = connectKey
        self.openPresets = openPresets
    }
}

// MARK: - Вкладка «ПК» в поповере строки меню

/// Макет: доска «Строка меню» (`MenuBar.dc.html`): имя ПК, карточка состояния, «Подключить в Moonlight», чипы пресетов.
/// Блоки «Буфер с ПК», «Перетащите файлы», «Открыть ссылку на ПК» — позже, с MU Link.
package struct PCStatusPanel: View {
    @ObservedObject private var monitor: PCStatusMonitor
    private let actions: PCStatusActions
    /// Имя ПК над карточкой; в панели значка ПК его заменяет заголовок раздела.
    private let showsName: Bool

    package init(monitor: PCStatusMonitor, actions: PCStatusActions, showsName: Bool = true) {
        self.monitor = monitor
        self.actions = actions
        self.showsName = showsName
    }

    package var body: some View {
        if monitor.target == nil {
            EmptyState("Адрес ПК не задан", systemImage: "pc",
                       message: "Добавьте ПК в Moonlight или задайте адрес в настройках «Windows-ПК».",
                       actionTitle: "Настройки Windows-ПК…", action: actions.openSettings)
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { _ in content }
        }
    }

    @ViewBuilder private var content: some View {
        if showsName { GroupLabel(monitor.target?.name ?? "ПК") }
        PCStatusCard(monitor: monitor)
        Button { actions.connect(monitor.selectedPreset) } label: {
            HStack(spacing: 8) {
                Label(actions.connectTitle, systemImage: "play.fill")
                if let key = actions.connectKey {
                    Text(key).font(DS.Font.manrope(12, .bold, relativeTo: .caption)).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.dsAccInk.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.graphite(.primary, size: .large))
        .disabled(!monitor.state.canConnect)
        .help(monitor.state.canConnect ? "Moonlight с пресетом «\(monitor.selectedPreset.name)»" : monitor.headline)
        PCPresetChips(monitor: monitor, launch: actions.connect)
    }
}

/// Карточка: значок ПК, «В сети 3 ч 12 мин», «пинг 18 мс · ДБЖ: от сети», метка состояния.
package struct PCStatusCard: View {
    @ObservedObject var monitor: PCStatusMonitor

    package init(monitor: PCStatusMonitor) { self.monitor = monitor }

    package var body: some View {
        ListCard {
            Row(monitor.headline, subtitle: monitor.detail, systemImage: "pc", tile: monitor.state == .online ? .accent : .neutral) {
                Pill(monitor.state.tone, monitor.pillText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Чипы пресетов: выбранный — с разрешением и к/с («Работа · 2560×1664 · 60»), остальные — имя.
/// Нажатие выбирает пресет и, когда ПК на связи, сразу открывает с ним стрим (`launch`); ПК не на связи — только выбор.
package struct PCPresetChips: View {
    @ObservedObject var monitor: PCStatusMonitor
    var launch: ((MoonlightPreset) -> Void)?

    package init(monitor: PCStatusMonitor, launch: ((MoonlightPreset) -> Void)? = nil) { self.monitor = monitor; self.launch = launch }

    package var body: some View {
        let selected = monitor.selectedPreset.id
        FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(monitor.presets) { preset in
                Chip(preset.id == selected ? "\(preset.name) · \(preset.width)×\(preset.height) · \(preset.fps)" : preset.name,
                     selected: preset.id == selected) { Self.tap(preset, monitor: monitor, launch: launch) }
                    .help(launch == nil || !monitor.state.canConnect ? preset.summary : "\(preset.summary) — открыть рабочий стол ПК с этим пресетом")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Пресет")
    }

    /// Нажатие на чип: выбрать пресет; ПК на связи — сразу открыть стрим с ним, иначе только выбор.
    @MainActor
    package static func tap(_ preset: MoonlightPreset, monitor: PCStatusMonitor, launch: ((MoonlightPreset) -> Void)?) {
        monitor.select(preset)
        if monitor.state.canConnect { launch?(preset) }
    }
}

// MARK: - Настройки «Windows-ПК»

/// Блоки страницы «Windows-ПК» (доска «Настройки»): «ПК и Moonlight» и «Строка меню и уведомления».
package struct PCStatusSettingsView: View {
    @ObservedObject private var monitor: PCStatusMonitor
    private let actions: PCStatusActions
    @AppStorage(PCStatusPrefs.icon) private var icon = true
    @AppStorage(PCStatusPrefs.notify) private var notify = true
    @AppStorage(PCStatusPrefs.autoConnect) private var autoConnect = false
    @AppStorage(PCStatusPrefs.address) private var address = ""
    @State private var editingAddress = false
    @State private var draftAddress = ""
    @State private var showPresets = false
    @State private var renaming = false
    @State private var newName = ""
    @AppStorage(PCStatusPrefs.name) private var ownName = ""

    package init(monitor: PCStatusMonitor, actions: PCStatusActions) {
        self.monitor = monitor
        self.actions = actions
    }

    package var body: some View {
        GroupLabel("ПК и Moonlight")
        ListCard {
            if let target = monitor.target {
                Row(target.name, subtitle: "\(monitor.headline) · \(monitor.detail)", systemImage: "pc") {
                    HStack(spacing: 8) {
                        // С MU Link имя меняется в блоке «Связь с ПК»; без него — здесь.
                        if monitor.link.host == nil {
                            Button("Переименовать") { newName = target.name; renaming = true }
                                .buttonStyle(.graphite(.secondary, size: .compact))
                        }
                        Pill(monitor.state.tone, monitor.pillText)
                    }
                }
                let preset = monitor.selectedPreset
                Row(actions.connectTitle, subtitle: "Пресет «\(preset.name)» · \(preset.summary)", systemImage: "play") {
                    HStack(spacing: 8) {
                        Button("Пресеты…") { if let open = actions.openPresets { open() } else { showPresets = true } }
                            .buttonStyle(.graphite(.secondary, size: .compact))
                        Button("Подключить") { actions.connect(preset) }
                            .buttonStyle(.graphite(.primary, size: .compact))
                            .disabled(!monitor.state.canConnect)
                    }
                }
            }
            addressRow
        }
        GroupLabel("Строка меню и уведомления")
        ListCard {
            ToggleRow("Значок ПК в строке меню", subtitle: "Зелёная точка — в сети, жёлтая — Sunshine не отвечает, серая — пропал",
                      systemImage: "menubar.rectangle", isOn: $icon)
            ToggleRow("ПК пропал / снова в сети",
                      subtitle: "«Похоже, нет света» — когда молчат и ПК, и его Tailscale. Своё окно Mac Utils, без системных уведомлений",
                      systemImage: "bolt", isOn: $notify)
            ToggleRow("Переподключать Moonlight сам", subtitle: "Когда ПК вернулся после света", systemImage: "arrow.clockwise", isOn: $autoConnect)
        }
        Footnote("Проверка — раз в 10 с: подключение к порту Moonlight (\(PCPorts.moonlight)) и, если он молчит, состояние ПК в Tailscale (только чтение). Sunshine, Tailscale и Moonlight Mac Utils не меняет.")
            .sheet(isPresented: $showPresets) { PCPresetsSheet(monitor: monitor, done: { showPresets = false }) }
            .alert("Имя ПК на этом Mac", isPresented: $renaming) {
                TextField("Например, Рабочий ПК", text: $newName)
                Button("Сохранить") { ownName = String(newName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)); monitor.settingsChanged() }
                Button("Как в Moonlight") { ownName = ""; monitor.settingsChanged() }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Видно только на этом Mac: в строке меню, окнах и настройках.")
            }
    }

    @ViewBuilder private var addressRow: some View {
        if editingAddress {
            Card {
                Text("Адрес ПК для проверки").font(DS.Font.rowTitle).foregroundStyle(.dsText)
                HStack(spacing: 10) {
                    TextField("", text: $draftAddress, prompt: Text("Пусто — из Moonlight"))
                        .textFieldStyle(.graphiteMono)
                        .frame(maxWidth: 320, alignment: .leading)
                        .accessibilityLabel("Адрес ПК")
                        .onSubmit(saveAddress)
                    Button("Сохранить", action: saveAddress).buttonStyle(.graphite(.primary, size: .compact))
                        .disabled(!draftValid)
                    Button("Отмена") { editingAddress = false }.buttonStyle(.graphite(.secondary, size: .compact))
                }
                if !draftValid {
                    Text("Только адрес или имя: буквы, цифры, точки, двоеточия и дефисы").font(DS.Font.caption).foregroundStyle(Color.dsRecInk)
                }
            }
        } else {
            Row("Адрес ПК", subtitle: monitor.target.map { "\($0.host) — \($0.source.text)" } ?? "Не задан: нет ни в Moonlight, ни в MU Link",
                systemImage: "network") {
                Button("Изменить") { draftAddress = address; editingAddress = true }.buttonStyle(.graphite(.secondary, size: .compact))
            }
        }
    }

    private var draftValid: Bool {
        let s = draftAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty || MoonlightCommand.isSafeHost(MoonlightPrefs.stripPort(s))
    }

    private func saveAddress() {
        guard draftValid else { return }
        address = draftAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        editingAddress = false
        monitor.settingsChanged()
    }
}

/// «Пресеты…»: выбрать пресет и настроить «Свой».
struct PCPresetsSheet: View {
    @ObservedObject var monitor: PCStatusMonitor
    let done: () -> Void
    @State private var custom = PCStatusPrefs.custom()
    @State private var mode: MoonlightPreset.DisplayMode?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text("Пресеты Moonlight").font(DS.Font.manrope(17, .heavy, relativeTo: .title3)).foregroundStyle(.dsText)
            ListCard {
                ForEach(monitor.presets) { preset in
                    Row(preset.name, subtitle: preset.id == MoonlightPreset.workID ? "\(preset.summary) · из настроек Moonlight" : preset.summary) {
                        if preset.id == monitor.selectedPreset.id {
                            Pill(.success, "Выбран")
                        } else {
                            Button("Выбрать") { monitor.select(preset) }.buttonStyle(.graphite(.secondary, size: .compact))
                        }
                    }
                }
            }
            GroupLabel("Свой")
            Card {
                HStack(spacing: 10) {
                    field("Ширина", $custom.width)
                    Text("×").foregroundStyle(.dsMute)
                    field("Высота", $custom.height)
                    field("К/с", $custom.fps)
                    field("Кбит/с", $custom.bitrate, width: 90)
                }
                Segmented(selection: $mode, options: [(nil, "Как в Moonlight")] + MoonlightPreset.DisplayMode.allCases.map { (Optional($0), $0.title) })
                if !custom.isValid {
                    Text("Разрешение 320×240…16384, 10–240 к/с, 500–500 000 Кбит/с").font(DS.Font.caption).foregroundStyle(Color.dsRecInk)
                }
            }
            HStack {
                Spacer()
                Button("Готово") {
                    var preset = custom
                    preset.displayMode = mode
                    if preset.isValid { PCStatusPrefs.saveCustom(preset); monitor.objectWillChange.send() }
                    done()
                }
                .buttonStyle(.graphite(.primary))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Space.l)
        .frame(width: 520)
        .background(Color.dsPanel)
        .onAppear { mode = custom.displayMode }
    }

    private func field(_ title: String, _ value: Binding<Int>, width: CGFloat = 70) -> some View {
        TextField(title, value: value, format: .number.grouping(.never))
            .textFieldStyle(.graphiteMono)
            .frame(width: width)
            .accessibilityLabel(title)
    }
}

// MARK: - Окна о ПК

/// Тексты окон (свои окна Mac Utils, не системные уведомления; доска «Уведомления»).
package enum PCNotice {
    package struct Text: Equatable {
        package var title: String
        package var detail: String?
        package var symbol: String
        package var tone: DS.Tone
        /// «Подключить» / «Позже».
        package var offersConnect: Bool
    }

    package static func text(_ event: PCEvent, name: String, tailscaleKnown: Bool) -> Text {
        switch event {
        case .gone(let lastHeard):
            let who = tailscaleKnown ? "Молчат и ПК, и его Tailscale" : "ПК не отвечает"
            return Text(title: "\(name) пропал — похоже, нет света", detail: "\(who) с \(PCStatusMonitor.clock(lastHeard))",
                        symbol: "bolt.fill", tone: .warning, offersConnect: false)
        case .sunshineDown:
            return Text(title: "Sunshine на ПК не отвечает", detail: "ПК в сети, но Moonlight подключиться не сможет",
                        symbol: "exclamationmark.triangle.fill", tone: .warning, offersConnect: false)
        case .back(let away):
            return Text(title: "\(name) снова в сети", detail: away.map { "Не было \(pcDuration($0))" },
                        symbol: "pc", tone: .success, offersConnect: true)
        }
    }
}
