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
        GroupLabel(L("Рабочий стол ПК"))
        ListCard {
            Row(L("Рабочий стол ПК"), subtitle: L("%@, кнопка в строке меню и пункт в ⌥Tab: Moonlight с нужным пресетом, на нужном мониторе", hotKey),
                systemImage: "play.display") {
                Button(L("Настроить")) { session.settingsShown = true }.buttonStyle(.graphite(.secondary, size: .compact))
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
    @AppStorage(PCDesktopPrefs.opener) private var opener = DesktopOpener.moonlight.rawValue
    @AppStorage(PCDesktopPrefs.codec) private var codec = BuiltinOptions.Codec.auto.rawValue
    @AppStorage(PCDesktopPrefs.yuv444) private var yuv444 = false
    @AppStorage(PCDesktopPrefs.keepScale) private var keepScale = false
    @Environment(\.openURL) private var openURL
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
            HStack { Spacer(); Button(L("Готово"), action: done).buttonStyle(.graphite(.primary)).keyboardShortcut(.defaultAction) }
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
        .alert(L("Как добавить разрешение"), isPresented: $howTo) {
            Button(L("Понятно"), role: .cancel) {}
        } message: {
            Text(L("На ПК, в стриме: откройте C:\\VirtualDisplayDriver\\vdd_settings.xml, добавьте строку разрешения рядом с остальными и сохраните. В VDD Control нажмите Restart Driver. Затем добавьте это разрешение в список здесь."))
        }
        .onAppear { vddDraft = VDDSettings.format(session.vdd) }
    }

    @ViewBuilder private var content: some View {
        Text(L("Рабочий стол ПК")).font(DS.Font.manrope(20, .heavy, relativeTo: .title2)).foregroundStyle(.dsText)
        Text(L("Mac Utils сам запускает Moonlight с нужным пресетом и ставит окно куда надо. К/с и задержку Moonlight наружу не отдаёт, поэтому на плашке их нет."))
            .font(DS.Font.caption).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)

        builtinSettings

        GroupLabel(L("Как открыть"))
        ListCard {
            Row(L("Сочетание"), subtitle: L("Открыть рабочий стол ПК или вывести окно вперёд. Меняется в «Сочетаниях клавиш»"), systemImage: "keyboard") {
                Text(hotKey).font(DS.Font.manrope(13, .bold, relativeTo: .callout)).foregroundStyle(.dsText)
            }
            ToggleRow(L("Пункт «Рабочий ПК» в ⌥Tab"), subtitle: L("Рядом с программами Mac, даже когда стрим не запущен"),
                      systemImage: "square.on.square", isOn: $switcherItem)
        }

        GroupLabel(L("Пресеты"))
        ListCard {
            ForEach(session.presets) { preset in
                Row(preset.name, subtitle: preset.summary(defaultMode: session.defaultMode),
                    systemImage: preset.id == "work" ? "checkmark" : (preset.id == "weak" ? "wifi" : "display"),
                    tile: preset.id == "work" ? .accent : .neutral) {
                    Button(L("Изменить")) { editing = preset }.buttonStyle(.graphite(.secondary, size: .compact))
                }
            }
            Row(L("Разрешения виртуального экрана ПК"),
                subtitle: L("Virtual Display Driver: %@ из vdd_settings.xml. Пресет — только из них", session.vdd.map(\.title).joined(separator: ", ")),
                systemImage: "display.2") {
                Button(L("Как добавить")) { howTo = true }.buttonStyle(.graphite(.secondary, size: .compact))
            }
            HStack(spacing: 10) {
                TextField("", text: $vddDraft, prompt: Text("2560x1664@60, 1920x1080@60"))
                    .textFieldStyle(.graphiteMono)
                    .accessibilityLabel(L("Разрешения виртуального экрана ПК"))
                    .onSubmit(saveVDD)
                Button(L("Сохранить"), action: saveVDD).buttonStyle(.graphite(.secondary, size: .compact))
                    .disabled(VDDSettings.parse(list: vddDraft).isEmpty)
            }
            .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.s)
        }

        GroupLabel(L("Окно"))
        ListCard {
            Row(L("Где открывать"), systemImage: "display") {
                Segmented(selection: $screen, options: DesktopScreenChoice.allCases.map { ($0.rawValue, $0.title) })
            }
            Row(L("Режим"), systemImage: "arrow.up.left.and.arrow.down.right") {
                Segmented(selection: $mode, options: [(MoonlightPreset.DisplayMode.fullscreen.rawValue, L("Весь экран")),
                                                      (MoonlightPreset.DisplayMode.borderless.rawValue, L("Без рамки")),
                                                      (MoonlightPreset.DisplayMode.windowed.rawValue, L("Окно (режим)"))])
            }
        }
        .onChange(of: screen) { session.savePresets(session.presets) }
        .onChange(of: mode) { session.savePresets(session.presets) }

        GroupLabel(L("Вместе с Mac"))
        ListCard {
            ToggleRow(L("Блокировать Windows при отключении"),
                      subtitle: L("Монитор у ПК после стрима не покажет рабочий стол. Не подтвердилось за 3 с — «ПК может быть не заблокирован»"),
                      systemImage: "lock", isOn: $lockOnDisconnect)
            ToggleRow(L("Закрывать зависший стрим"), subtitle: L("ПК пропал — окно Moonlight закрывается, вместо него «ПК пропал»"),
                      systemImage: "bolt", isOn: $closeHung)
            Row(L("⌘Q в окне стрима"), subtitle: L("Не закрывает Moonlight — настраивается в «Клавиатуре Mac в Moonlight»"), systemImage: "command")
        }
    }

    /// «Чем открывать» и то, что есть только у встроенного стрима: кодек, 4:4:4, «О компоненте».
    @ViewBuilder private var builtinSettings: some View {
        let available = session.builtin?.isAvailable == true
        GroupLabel(L("Чем открывать"))
        ListCard {
            Row(L("Чем открывать"),
                subtitle: available ? L("Встроенный — окно MU Stream из Mac Utils. Moonlight — отдельная программа, если установлена")
                                    : L("Встроенного стрима нет в этой сборке Mac Utils — открывает Moonlight"),
                systemImage: "play.display") {
                if available {
                    Segmented(selection: $opener, options: [(DesktopOpener.builtin.rawValue, L("Встроенный")), (DesktopOpener.moonlight.rawValue, "Moonlight")])
                }
            }
            if available, opener == DesktopOpener.builtin.rawValue {
                Row(L("Кодек"), subtitle: L("Авто выбирает лучший, который поддерживают ПК и этот Mac"), systemImage: "film") {
                    Segmented(selection: $codec, options: [(BuiltinOptions.Codec.auto.rawValue, L("Авто")), (BuiltinOptions.Codec.hevc.rawValue, "HEVC"),
                                                           (BuiltinOptions.Codec.h264.rawValue, "H.264")])
                }
                ToggleRow(L("Чёткий цветной текст (4:4:4)"), subtitle: L("Если поддерживает видеокарта ПК; нагрузка на сеть больше"),
                          systemImage: "textformat", isOn: $yuv444)
                ToggleRow(L("Не менять масштаб Mac"),
                          subtitle: L("На весь экран программы Mac остаются прежнего размера, а картинка ПК чуть мягче. Действует со следующего подключения"),
                          systemImage: "rectangle.and.text.magnifyingglass", isOn: $keepScale)
                Row(L("О компоненте"), subtitle: L("MU Stream — отдельная открытая программа под лицензией GPLv3, использует moonlight-common-c"),
                    systemImage: "doc.text") {
                    if let source = session.builtin?.sourceURL {
                        Button(L("Исходный код")) { openURL(source) }.buttonStyle(.graphite(.secondary, size: .compact))
                            .help(source.absoluteString)
                    }
                    if let folder = session.builtin?.licensesFolder {
                        Button(L("Лицензии")) { openURL(folder) }.buttonStyle(.graphite(.secondary, size: .compact))
                    }
                }
            }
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

    /// «Авто» — битрейт считает Moonlight или MU Stream; снятая галочка — своё число (по умолчанию 20 Мбит/с).
    private var autoBitrate: Binding<Bool> {
        Binding(get: { preset.bitrate == MoonlightPreset.autoBitrate },
                set: { preset.bitrate = $0 ? MoonlightPreset.autoBitrate : 20_000 })
    }

    private var sizes: [VDDResolution] {
        var seen = Set<String>()
        return vdd.filter { seen.insert($0.size).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(L("Пресет «%@»", preset.name)).font(DS.Font.manrope(17, .heavy, relativeTo: .title3)).foregroundStyle(.dsText)
            Card {
                Text(L("Название")).font(DS.Font.rowTitle).foregroundStyle(.dsText)
                TextField("", text: $preset.name).textFieldStyle(.graphiteMono).accessibilityLabel(L("Название"))
                Text(L("Разрешение")).font(DS.Font.rowTitle).foregroundStyle(.dsText)
                Picker(L("Разрешение"), selection: $preset.resolution) {
                    Text(L("По монитору")).tag(VDDResolution?.none)
                    ForEach(sizes, id: \.self) { r in Text(r.size).tag(Optional(VDDResolution(width: r.width, height: r.height, hz: 60))) }
                }
                .labelsHidden()
                HStack(spacing: 10) {
                    Text(L("К/с")).font(DS.Font.rowTitle).foregroundStyle(.dsText)
                    Segmented(selection: $preset.fps, options: [(30, "30"), (60, "60")])
                    Text(L("Кбит/с")).font(DS.Font.rowTitle).foregroundStyle(.dsText)
                    Toggle(L("Авто"), isOn: autoBitrate).toggleStyle(.checkbox)
                    if preset.bitrate != MoonlightPreset.autoBitrate {
                        TextField("", value: $preset.bitrate, format: .number.grouping(.never))
                            .textFieldStyle(.graphiteMono).frame(width: 90).accessibilityLabel(L("Битрейт, Кбит/с"))
                    }
                }
                Text(L("Режим")).font(DS.Font.rowTitle).foregroundStyle(.dsText)
                Segmented(selection: $preset.displayMode, options: [(nil, L("Как в «Окне»")), (.fullscreen, L("Весь экран")), (.borderless, L("Без рамки")), (.windowed, L("Окно (режим)"))])
            }
            HStack {
                Spacer()
                Button(L("Отмена"), action: cancel).buttonStyle(.graphite(.secondary))
                Button(L("Сохранить")) { save(preset) }.buttonStyle(.graphite(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(preset.name.trimmingCharacters(in: .whitespaces).isEmpty || !(preset.bitrate == MoonlightPreset.autoBitrate || (500...500_000).contains(preset.bitrate)))
            }
        }
        .padding(DS.Space.l)
        .frame(width: 520)
        .background(Color.dsPanel)
    }
}
