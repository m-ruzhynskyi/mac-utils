import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUWinter

/// Настройки → «Ещё» → «Зима»: вкладки Снег, Огни, Гости, Сияющие, Звук, Мониторы, Общее (как в макете);
/// обои — окно из «Общее» и из меню «Зима › Обои…».
struct WinterPage: View {
    @ObservedObject private var winter: WinterController
    @ObservedObject private var wallpapers = WinterWallpaperManager.shared
    @State private var tab: Tab

    init(winter: WinterController = .shared, tab: Tab = .snow) {
        self.winter = winter
        _tab = State(initialValue: tab)
    }

    enum Tab: String, CaseIterable { case snow, lights, guests, glow, sound, displays, general }

    private func bind<T: Equatable>(_ key: WritableKeyPath<WinterSettings, T>) -> Binding<T> {
        Binding(get: { winter.settings[keyPath: key] }, set: { v in winter.update { $0[keyPath: key] = v } })
    }

    private func level(_ key: WritableKeyPath<WinterSettings, Int>) -> Binding<Double> {
        Binding(get: { Double(winter.settings[keyPath: key]) }, set: { v in winter.update { $0[keyPath: key] = Int(v.rounded()) } })
    }

    var body: some View {
        SettingsPage(.winter, isOn: Binding(get: { winter.settings.enabled }, set: { winter.setEnabled($0) }), toggleLabel: "Зима") {
            if winter.settings.enabled, case let .paused(reason) = winter.state {
                ListCard {
                    Row(reason.title, systemImage: "pause.circle") {
                        if reason == .user {
                            Button("Возобновить") { winter.togglePause() }.buttonStyle(.graphite(.secondary, size: .compact))
                        }
                    }
                }
            }
            Segmented(selection: $tab, options: [(.snow, "Снег"), (.lights, "Огни"), (.guests, "Гости"), (.glow, "Сияющие"), (.sound, "Звук"), (.displays, "Мониторы"), (.general, "Общее")])
            switch tab {
            case .snow: snow
            case .lights: lights
            case .guests: guests
            case .glow: glow
            case .sound: sound
            case .displays: displays
            case .general: general
            }
        }
        .sheet(isPresented: $wallpapers.showPicker) { WinterWallpaperSheet() }
    }

    // MARK: Снег

    @ViewBuilder private var snow: some View {
        // Главный переключатель — в своей карточке: внутри `.disabled(!snowOn)` выключенный снег было бы не включить.
        ListCard {
            ToggleRow("Снегопад", subtitle: Self.snowSubtitle(winter.settings), systemImage: "snowflake", isOn: bind(\.snowOn))
        }
        ListCard {
            SliderRow("Плотность", systemImage: "cloud.snow", value: level(\.density), in: 1...5) { Self.densityTitle(Int($0.rounded())) }
            SliderRow("Размер снежинок", systemImage: "circle.grid.2x1", value: level(\.flakeSize), in: 1...5) { "\(Int($0.rounded()))" }
            SliderRow("Скорость", systemImage: "arrow.down", value: level(\.speed), in: 1...5) { "\(Int($0.rounded()))" }
            Row("Ветер", systemImage: "wind") {
                Segmented(selection: bind(\.wind), options: WinterWind.allCases.map { ($0, $0.title) })
            }
            SliderRow("Сила ветра", systemImage: "wind.circle", value: level(\.windStrength), in: 1...5) { "\(Int($0.rounded()))" }
            ToggleRow("Глубина", subtitle: "Три слоя снега с разным размытием", systemImage: "square.3.layers.3d", isOn: bind(\.depth))
        }
        .disabled(!winter.settings.snowOn)
        if !winter.settings.snowOn { Footnote("Плотность, снежинки и ветер настраиваются, когда «Снегопад» включён.") }
        GroupLabel("Сугробы")
        ListCard {
            ToggleRow("На окнах", subtitle: "Только на видимой части верхней кромки", systemImage: "macwindow", isOn: bind(\.driftsOnWindows))
            ToggleRow("На Доке", subtitle: "Нет, если Док сбоку или скрывается", systemImage: "dock.rectangle", isOn: bind(\.driftOnDock))
            ToggleRow("Внизу экрана", systemImage: "square.bottomhalf.filled", isOn: bind(\.driftsOnGround))
            Row("Лежащий снег", systemImage: "wand.and.rays") {
                Button("Расчистить") { winter.clearSnow() }
                    .buttonStyle(.graphite(.secondary, size: .compact))
                    .disabled(!winter.settings.enabled)
            }
        }
        Footnote("Сугробы растут постепенно. Окно передвинули — снег едет с ним; встряхнули или закрыли — осыпается.")
        GroupLabel("Снеговики и ёлки")
        ListCard {
            Row("Слепить снеговика", subtitle: "Или ⌥-клик по сугробу внизу экрана", systemImage: "snowflake.circle") {
                Button("Слепить") { winter.addSnowman() }
                    .buttonStyle(.graphite(.secondary, size: .compact))
                    .disabled(!winter.canAddSnowman)
            }
            Row("Ёлка с огоньками", subtitle: "Не больше трёх", systemImage: "tree") {
                Button("Добавить") { winter.addTree() }
                    .buttonStyle(.graphite(.secondary, size: .compact))
                    .disabled(!winter.canAddTree)
            }
            Row("Убрать декорации", subtitle: "Снеговики и ёлки тают, сугробы расчищаются", systemImage: "trash") {
                Button("Убрать") { winter.removeDecorations() }
                    .buttonStyle(.graphite(.secondary, size: .compact))
                    .disabled(!winter.settings.enabled)
            }
        }
        Footnote("Ком катают мышью — растёт и оставляет след. Ком на ком — снеговик до трёх ярусов. Перетаскивайте куда угодно: на землю, Док или окно. Двойной клик — разрушить. Мышь ловят только сами фигуры.")
    }

    static func snowSubtitle(_ s: WinterSettings) -> String {
        if s.snowOn { return "Снег идёт поверх окон и копится сугробами" }
        return s.garlandOn ? "Выключен — остаются только огни" : "Выключен"
    }

    static func densityTitle(_ v: Int) -> String {
        ["Редкий", "Лёгкий", "Обычный", "Густой", "Метель"][min(4, max(0, v - 1))]
    }

    // MARK: Огни

    @ViewBuilder private var lights: some View {
        ListCard {
            ToggleRow("Гирлянда", subtitle: "Под строкой меню. Меню кликается как раньше", systemImage: "lightbulb.2", isOn: bind(\.garlandOn))
        }
        ListCard {
            Row("Режим", systemImage: "sparkles") {
                Segmented(selection: bind(\.garlandMode), options: GarlandMode.allCases.map { ($0, $0 == .chase ? "Бегущий" : $0.title) })
            }
            Row("Цвета", systemImage: "paintpalette") {
                Segmented(selection: bind(\.palette), options: GarlandPalette.allCases.map { ($0, $0 == .multi ? "Разные" : $0.title) })
            }
            Row("Яркость", systemImage: "sun.max") {
                Segmented(selection: bind(\.garlandBrightness), options: GarlandBrightness.allCases.map { ($0, $0.title) })
            }
            ToggleRow("Звёздочки и ёлочки", systemImage: "star", isOn: bind(\.starsAndTrees))
        }
        .disabled(!winter.settings.garlandOn)
        if !winter.settings.garlandOn { Footnote("Режим, цвета и яркость настраиваются, когда «Гирлянда» включена.") }
        Footnote("При «Уменьшить движение» в системе огни горят ровно или медленно дышат.")
    }

    // MARK: Гости

    private func guestOn(_ k: GuestKind) -> Binding<Bool> {
        Binding(get: { winter.settings.guestKinds.contains(k) },
                set: { on in winter.update { s in s.guestKinds.removeAll { $0 == k }; if on { s.guestKinds.append(k) } } })
    }

    @ViewBuilder private var guests: some View {
        ListCard {
            ToggleRow("Пингвинёнок", subtitle: "Ходит вперевалку, хлопает крылышками", systemImage: "bird", isOn: guestOn(.penguin))
            ToggleRow("Снегири", subtitle: "Пара: садятся на окна, Док и сугробы", systemImage: "bird.fill", isOn: guestOn(.bullfinches))
            ToggleRow("Заяц", subtitle: "Беляк, прыгает по сугробу", systemImage: "hare", isOn: guestOn(.hare))
            ToggleRow("Лиса", subtitle: "Мышкует — ныряет в снег", systemImage: "pawprint", isOn: guestOn(.fox))
        }
        ListCard {
            ToggleRow("Заходят сами", subtitle: "Уходят через 1–3 минуты. Одновременно не больше трёх", systemImage: "clock.arrow.circlepath", isOn: bind(\.guestsAuto))
            Row("Как часто", systemImage: "timer") {
                Segmented(selection: bind(\.guestInterval), options: WinterSettings.guestIntervals.map { ($0, $0 == 60 ? "час" : "\($0) мин") })
            }
            .disabled(!winter.settings.guestsAuto)
        }
        GroupLabel("Позвать сейчас")
        ListCard {
            Row("Гость придёт на экран, где вы работаете", systemImage: "hand.wave") {
                HStack(spacing: 6) {
                    ForEach(GuestKind.allCases, id: \.self) { k in
                        Button(k.title) { winter.callGuest(k) }
                            .buttonStyle(.graphite(.secondary, size: .compact))
                            .disabled(!winter.canCallGuest(k))
                    }
                }
            }
        }
        Footnote("Гости не заходят под курсор и не садятся на кнопки заголовка окна. Клик по гостю — он отзовётся.")
    }

    // MARK: Сияющие звери

    private func glowOn(_ k: GlowKind) -> Binding<Bool> {
        Binding(get: { winter.settings.glowKinds.contains(k) },
                set: { on in winter.update { s in s.glowKinds.removeAll { $0 == k }; if on { s.glowKinds.append(k) } } })
    }

    /// Как часто: 30 мин / 10 мин / час / только по вызову (0).
    private var glowEvery: Binding<Int> {
        Binding(get: { winter.settings.glowAuto ? winter.settings.glowInterval : 0 },
                set: { v in winter.update { s in s.glowAuto = v != 0; if v != 0 { s.glowInterval = v } } })
    }

    @ViewBuilder private var glow: some View {
        ListCard {
            ToggleRow("Олень", subtitle: "Идёт по сугробу, щиплет снег, оглядывается", systemImage: "sparkles", isOn: glowOn(.deer))
            ToggleRow("Лиса", subtitle: "Пробегает рысью, оставляет следы-искры", systemImage: "sparkle", isOn: glowOn(.fox))
            ToggleRow("Сова", subtitle: "Прилетает и садится на окно", systemImage: "moon.stars", isOn: glowOn(.owl))
        }
        ListCard {
            Row("Приходят сами", systemImage: "clock.arrow.circlepath") {
                Segmented(selection: glowEvery, options: [(30, "30 мин"), (10, "10 мин"), (60, "час"), (0, "по вызову")])
            }
            SliderRow("Яркость", systemImage: "sun.max", value: level(\.glowBrightness), in: 1...5) { "\(Int($0.rounded()))" }
            ToggleRow("Свет на снег и окна", subtitle: "Мягкий отсвет вокруг зверя", systemImage: "light.max", isOn: bind(\.glowLight))
        }
        GroupLabel("Позвать сейчас")
        ListCard {
            Row("Зверь придёт на экран, где вы работаете", systemImage: "wand.and.stars") {
                HStack(spacing: 6) {
                    Button("Случайного") { winter.summonGlow(nil) }
                        .buttonStyle(.graphite(.secondary, size: .compact))
                        .disabled(!winter.canSummonGlow)
                    ForEach(GlowKind.allCases, id: \.self) { k in
                        Button(k.title) { winter.summonGlow(k) }
                            .buttonStyle(.graphite(.secondary, size: .compact))
                            .disabled(!winter.canSummonGlow)
                    }
                }
            }
        }
        Footnote("Звери из света: появляются во вспышке искр и тают. Не больше одного на экран. На светлой теме — мягче.")
    }

    // MARK: Звук

    @ViewBuilder private var sound: some View {
        ListCard {
            ToggleRow("Звуки зимы", subtitle: "По умолчанию выключены. Молчат на созвоне и на паузе", systemImage: "speaker.wave.2", isOn: bind(\.soundOn))
        }
        ListCard {
            SliderRow("Ветер", systemImage: "wind", value: level(\.soundWind), in: 0...5) { Self.soundLevel(Int($0.rounded())) }
            SliderRow("Хруст снега", systemImage: "shoeprints.fill", value: level(\.soundCrunch), in: 0...5) { Self.soundLevel(Int($0.rounded())) }
            SliderRow("Камин", systemImage: "flame", value: level(\.soundFire), in: 0...5) { Self.soundLevel(Int($0.rounded())) }
        }
        .disabled(!winter.settings.soundOn)
        Footnote("Ветер следует за порывами снега, хруст — когда катите ком или снег срывается с окна. Пресеты «Атмосферы» подбирают громкости, но звук не включают. Звуки синтезируются на лету, без записей; лицензия CC0.")
    }

    private static func soundLevel(_ v: Int) -> String { v == 0 ? "выкл." : "\(v)" }

    // MARK: Мониторы

    @ViewBuilder private var displays: some View {
        ListCard {
            ForEach(NSScreen.screens.compactMap { s in s.displayID.map { (s, $0) } }, id: \.1) { screen, id in
                let key = WinterController.key(for: id)
                ToggleRow(screen.localizedName, subtitle: screen == NSScreen.screens.first ? "Основной" : nil, systemImage: "display",
                          isOn: Binding(get: { !winter.settings.disabledDisplays.contains(key) },
                                        set: { on in winter.update { s in
                                            s.disabledDisplays.removeAll { $0 == key }
                                            if !on { s.disabledDisplays.append(key) }
                                        } }))
            }
            ToggleRow("Над полноэкранными программами", subtitle: "Иначе там зимы нет", systemImage: "arrow.up.left.and.arrow.down.right",
                      isOn: bind(\.overFullscreen))
        }
        Footnote("На виртуальном экране «Скрытого экрана» зимы не бывает.")
    }

    // MARK: Общее

    @ViewBuilder private var general: some View {
        ListCard {
            ToggleRow("Показывать на снимках, записи и в трансляции", subtitle: "Зрители увидят снег и огни. По умолчанию зима видна только вам",
                      systemImage: "record.circle", isOn: bind(\.showInCapture))
            ToggleRow("Пауза во время трансляции", systemImage: "dot.radiowaves.left.and.right", isOn: bind(\.pauseDuringBroadcast))
            Row("Производительность", subtitle: "На батарее и в энергосбережении всегда Эко", systemImage: "gauge.with.dots.needle.33percent") {
                Segmented(selection: bind(\.performance), options: WinterPerformance.allCases.map { ($0, $0.title) })
            }
        }
        GroupLabel("Пауза, пока программа впереди")
        AppListEditor(WinterAppList.pause, fallbackSymbol: "pause.rectangle") { EmptyView() }
        GroupLabel("Не копить снег над окнами программ")
        AppListEditor(WinterAppList.noDrift, fallbackSymbol: "macwindow") { EmptyView() }
        ListCard {
            Row("Обои", subtitle: wallpapers.applied.map { "Сейчас: «\($0.title)»" } ?? "\(WinterWallpaper.allCases.count) зимних картин", systemImage: "photo.on.rectangle") {
                Button("Выбрать…") { wallpapers.showPicker = true }.buttonStyle(.graphite(.secondary, size: .compact))
            }
        }
        ListCard {
            Row("Сцена", subtitle: "Забыть весь лежащий снег", systemImage: "arrow.counterclockwise") {
                Button("Сбросить") { winter.resetScene() }.buttonStyle(.graphite(.secondary, size: .compact))
            }
        }
    }
}

/// Списки программ «Зимы» для общего редактора списков.
@MainActor
final class WinterAppList: ObservableObject, AppListStore {
    static let pause = WinterAppList(\.pauseApps, defaults: [WinterSettings.moonlightBundleID])
    static let noDrift = WinterAppList(\.noDriftApps, defaults: [])

    private let key: WritableKeyPath<WinterSettings, [String]>
    private let defaults: [String]

    init(_ key: WritableKeyPath<WinterSettings, [String]>, defaults: [String]) {
        self.key = key
        self.defaults = defaults
    }

    var list: [String] { WinterController.shared.settings[keyPath: key] }

    func add(_ entry: String) {
        objectWillChange.send()
        let key = self.key
        WinterController.shared.update { s in s[keyPath: key] = AppExclusions.adding(entry, to: s[keyPath: key]) }
    }

    func remove(_ entry: String) {
        objectWillChange.send()
        let key = self.key
        WinterController.shared.update { $0[keyPath: key].removeAll { $0 == entry } }
    }

    func resetToDefaults() {
        objectWillChange.send()
        let key = self.key, defaults = self.defaults
        WinterController.shared.update { $0[keyPath: key] = defaults }
    }

    func isExcluded(_ bundleID: String?) -> Bool { AppExclusions.matches(bundleID, in: list) }
}
