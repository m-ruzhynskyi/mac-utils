import MUDesign
import MUPCStatus
import SwiftUI

/// Строка «Рабочий стол ПК · Настроить» на странице «Windows-ПК» и лист с настройками (доска «Рабочий стол ПК»).
package struct PCDesktopSettingsRow: View {
    @ObservedObject private var session: DesktopSession
    private let hotKey: String

    package init(session: DesktopSession, hotKey: String) {
        self.session = session
        self.hotKey = hotKey
    }

    package var body: some View {
        GroupLabel("Рабочий стол ПК")
        ListCard {
            Row("Рабочий стол ПК", subtitle: "\(hotKey), кнопка в строке меню и пункт в ⌥Tab: Moonlight с нужным пресетом, на нужном мониторе",
                systemImage: "play.display") {
                Button("Настроить") { session.settingsShown = true }.buttonStyle(.graphite(.secondary, size: .compact))
            }
        }
        .sheet(isPresented: $session.settingsShown) {
            PCDesktopSettingsSheet(session: session, hotKey: hotKey, done: { session.settingsShown = false })
        }
    }
}

/// Лист «Рабочий стол ПК»: как открыть, пресеты, разрешения ПК, окно, вместе с Mac.
package struct PCDesktopSettingsSheet: View {
    @ObservedObject var session: DesktopSession
    let hotKey: String
    let done: () -> Void
    @AppStorage(PCDesktopPrefs.switcherItem) private var switcherItem = true
    @AppStorage(PCDesktopPrefs.lockOnDisconnect) private var lockOnDisconnect = true
    @AppStorage(PCDesktopPrefs.closeHung) private var closeHung = true
    @AppStorage(PCDesktopPrefs.screen) private var screen = DesktopScreenChoice.cursor.rawValue
    @AppStorage(PCDesktopPrefs.mode) private var mode = MoonlightPreset.DisplayMode.fullscreen.rawValue
    @AppStorage(PCDesktopPrefs.vddList) private var vddList = ""
    @State private var editing: DesktopPreset?
    @State private var howTo = false
    @State private var vddDraft = ""

    package init(session: DesktopSession, hotKey: String, done: @escaping () -> Void) {
        self.session = session; self.hotKey = hotKey; self.done = done
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.m) { content }.padding(DS.Space.l)
            }
            Divider()
            HStack { Spacer(); Button("Готово", action: done).buttonStyle(.graphite(.primary)).keyboardShortcut(.defaultAction) }
                .padding(DS.Space.m)
        }
        .frame(width: 640, height: 720)
        .background(Color.dsPanel)
        .sheet(item: $editing) { preset in
            PCDesktopPresetEditor(preset: preset, vdd: session.vdd, defaultMode: session.defaultMode) { edited in
                var list = session.presets
                if let i = list.firstIndex(where: { $0.id == edited.id }) { list[i] = edited }
                session.savePresets(list)
                editing = nil
            } cancel: { editing = nil }
        }
        .alert("Как добавить разрешение", isPresented: $howTo) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text("На ПК, в стриме: откройте C:\\VirtualDisplayDriver\\vdd_settings.xml, добавьте строку разрешения рядом с остальными и сохраните. В VDD Control нажмите Restart Driver. Затем добавьте это разрешение в список здесь.")
        }
        .onAppear { vddDraft = VDDSettings.format(session.vdd) }
    }

    @ViewBuilder private var content: some View {
        Text("Рабочий стол ПК").font(DS.Font.manrope(20, .heavy, relativeTo: .title2)).foregroundStyle(.dsText)
        Text("Mac Utils сам запускает Moonlight с нужным пресетом и ставит окно куда надо. К/с и задержку Moonlight наружу не отдаёт, поэтому на плашке их нет.")
            .font(DS.Font.caption).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)

        GroupLabel("Как открыть")
        ListCard {
            Row("Сочетание", subtitle: "Открыть рабочий стол ПК или вывести окно вперёд. Меняется в «Сочетаниях клавиш»", systemImage: "keyboard") {
                Text(hotKey).font(DS.Font.manrope(13, .bold, relativeTo: .callout)).foregroundStyle(.dsText)
            }
            ToggleRow("Пункт «Рабочий ПК» в ⌥Tab", subtitle: "Рядом с программами Mac, даже когда стрим не запущен",
                      systemImage: "square.on.square", isOn: $switcherItem)
        }

        GroupLabel("Пресеты")
        ListCard {
            ForEach(session.presets) { preset in
                Row(preset.name, subtitle: preset.summary(defaultMode: session.defaultMode),
                    systemImage: preset.id == "work" ? "checkmark" : (preset.id == "weak" ? "wifi" : "display"),
                    tile: preset.id == "work" ? .accent : .neutral) {
                    Button("Изменить") { editing = preset }.buttonStyle(.graphite(.secondary, size: .compact))
                }
            }
            Row("Разрешения виртуального экрана ПК",
                subtitle: "Virtual Display Driver: \(session.vdd.map(\.title).joined(separator: ", ")) из vdd_settings.xml. Пресет — только из них",
                systemImage: "display.2") {
                Button("Как добавить") { howTo = true }.buttonStyle(.graphite(.secondary, size: .compact))
            }
            HStack(spacing: 10) {
                TextField("", text: $vddDraft, prompt: Text("2560x1664@60, 1920x1080@60"))
                    .textFieldStyle(.graphiteMono)
                    .accessibilityLabel("Разрешения виртуального экрана ПК")
                    .onSubmit(saveVDD)
                Button("Сохранить", action: saveVDD).buttonStyle(.graphite(.secondary, size: .compact))
                    .disabled(VDDSettings.parse(list: vddDraft).isEmpty)
            }
            .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.s)
        }

        GroupLabel("Окно")
        ListCard {
            Row("Где открывать", systemImage: "display") {
                Segmented(selection: $screen, options: DesktopScreenChoice.allCases.map { ($0.rawValue, $0.title) })
            }
            Row("Режим", systemImage: "arrow.up.left.and.arrow.down.right") {
                Segmented(selection: $mode, options: [(MoonlightPreset.DisplayMode.fullscreen.rawValue, "Весь экран"),
                                                      (MoonlightPreset.DisplayMode.borderless.rawValue, "Без рамки"),
                                                      (MoonlightPreset.DisplayMode.windowed.rawValue, "Окно")])
            }
        }
        .onChange(of: screen) { session.savePresets(session.presets) }
        .onChange(of: mode) { session.savePresets(session.presets) }

        GroupLabel("Вместе с Mac")
        ListCard {
            ToggleRow("Блокировать Windows при отключении",
                      subtitle: "Монитор у ПК после стрима не покажет рабочий стол. Не подтвердилось за 3 с — «ПК может быть не заблокирован»",
                      systemImage: "lock", isOn: $lockOnDisconnect)
            ToggleRow("Закрывать зависший стрим", subtitle: "ПК пропал — окно Moonlight закрывается, вместо него «ПК пропал»",
                      systemImage: "bolt", isOn: $closeHung)
            Row("⌘Q в окне стрима", subtitle: "Не закрывает Moonlight — настраивается в «Клавиатуре Mac в Moonlight»", systemImage: "command")
        }
    }

    private func saveVDD() {
        let list = VDDSettings.parse(list: vddDraft)
        guard !list.isEmpty else { return }
        vddList = VDDSettings.format(list)
        vddDraft = vddList
        session.savePresets(session.presets)
    }
}

/// «Изменить» пресет: разрешение — только из списка ПК (или по монитору), к/с, битрейт, режим.
struct PCDesktopPresetEditor: View {
    @State var preset: DesktopPreset
    let vdd: [VDDResolution]
    let defaultMode: MoonlightPreset.DisplayMode
    let save: (DesktopPreset) -> Void
    let cancel: () -> Void

    private var sizes: [VDDResolution] {
        var seen = Set<String>()
        return vdd.filter { seen.insert($0.size).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text("Пресет «\(preset.name)»").font(DS.Font.manrope(17, .heavy, relativeTo: .title3)).foregroundStyle(.dsText)
            Card {
                Text("Название").font(DS.Font.rowTitle).foregroundStyle(.dsText)
                TextField("", text: $preset.name).textFieldStyle(.graphiteMono).accessibilityLabel("Название")
                Text("Разрешение").font(DS.Font.rowTitle).foregroundStyle(.dsText)
                Picker("Разрешение", selection: $preset.resolution) {
                    Text("По монитору").tag(VDDResolution?.none)
                    ForEach(sizes, id: \.self) { r in Text(r.size).tag(Optional(VDDResolution(width: r.width, height: r.height, hz: 60))) }
                }
                .labelsHidden()
                HStack(spacing: 10) {
                    Text("К/с").font(DS.Font.rowTitle).foregroundStyle(.dsText)
                    Segmented(selection: $preset.fps, options: [(30, "30"), (60, "60")])
                    Text("Кбит/с").font(DS.Font.rowTitle).foregroundStyle(.dsText)
                    TextField("", value: $preset.bitrate, format: .number.grouping(.never))
                        .textFieldStyle(.graphiteMono).frame(width: 90).accessibilityLabel("Битрейт, Кбит/с")
                }
                Text("Режим").font(DS.Font.rowTitle).foregroundStyle(.dsText)
                Segmented(selection: $preset.displayMode, options: [(nil, "Как в «Окне»"), (.fullscreen, "Весь экран"), (.borderless, "Без рамки"), (.windowed, "Окно")])
            }
            HStack {
                Spacer()
                Button("Отмена", action: cancel).buttonStyle(.graphite(.secondary))
                Button("Сохранить") { save(preset) }.buttonStyle(.graphite(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(preset.name.trimmingCharacters(in: .whitespaces).isEmpty || !(500...500_000).contains(preset.bitrate))
            }
        }
        .padding(DS.Space.l)
        .frame(width: 520)
        .background(Color.dsPanel)
    }
}

/// `--pc-desktop-selftest`: команды (Moonlight запущен / не запущен), выбранный монитор, разбор примера `vdd_settings.xml`. Ничего не запускается.
package enum PCDesktopSelfTest {
    package static let flag = "--pc-desktop-selftest"

    @MainActor
    package static func run(session: DesktopSession, monitor: PCStatusMonitor, screens: [DesktopScreen], log: (String) -> Void) -> [String] {
        var lines: [String] = []
        func say(_ s: String) { lines.append(s); log("самопроверка рабочего стола ПК: \(s)") }
        let parsed = VDDSettings.parse(xml: Data(VDDSettings.sampleXML.utf8))
        say("пример vdd_settings.xml: \(parsed.map(\.title).joined(separator: ", "))")
        say("разрешения ПК в настройках: \(session.vdd.map(\.title).joined(separator: ", "))")
        say("мониторы Mac: " + screens.map { "\($0.name) \(Int($0.pixels.width))×\(Int($0.pixels.height))\($0.isBuiltin ? " (встроенный)" : "")" }.joined(separator: ", "))
        let screen = session.targetScreen
        say("откроется на: \(screen?.name ?? "—") (\(PCDesktopPrefs.screenChoice().title))")
        switch session.desktopAppKnown {
        case true?: say("приложение «\(MoonlightCommand.app)» в Moonlight: есть")
        case false?: say("приложение «\(MoonlightCommand.app)» в Moonlight: нет — Moonlight не найдёт его на ПК")
        case nil: say("приложение «\(MoonlightCommand.app)» в Moonlight: список приложений ПК ещё не получен")
        }
        say("Moonlight сейчас: \(session.moonlightRunning ? "запущен" : "не запущен")")
        for preset in session.resolvedPresets() {
            guard let preview = session.launchPreview(preset) else { say("«\(preset.name)»: нет адреса ПК или пресет вне пределов"); continue }
            say("«\(preset.name)», Moonlight не запущен: \(preview.notRunning) — не запускаю")
            say("«\(preset.name)», Moonlight уже запущен: \(preview.running) — не запускаю")
        }
        if let host = monitor.target?.host, let quit = MoonlightCommand.quitArguments(host: host) {
            say("«Отключиться»: блокировка (MU Link, ack 3 с) → Moonlight \(quit.joined(separator: " ")) — не запускаю")
        }
        return lines
    }
}
