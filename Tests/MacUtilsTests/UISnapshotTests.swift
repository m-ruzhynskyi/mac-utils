import AppKit
import IOSurface
import SwiftUI
import XCTest
@testable import MacUtils
@testable import MUDock
@testable import MUCore
@testable import MUDesign
import MUPCPower
import MUPCClipboard
import MUPCLinks
@testable import MUCutPaste
@testable import MUAppSwitcher
@testable import MUUninstaller
@testable import MUWellbeing
@testable import MUMeetings
@testable import MUQR
@testable import MUAudio
@testable import MUDropShelf
@testable import MUCheatSheet
@testable import MUScreenShare
@testable import MUScreenshot
@testable import MUTextEditor
@testable import MUPCStatus
@testable import MUPCDesktop
@testable import MUPCFiles
import MUL10n
@testable import MUAnnotate
import MUFeatureCatalog

/// Снимки интерфейса в PNG, чтобы дизайн можно было посмотреть без запуска приложения.
/// Работает только с `MU_SNAPSHOTS=<папка>`; без неё тест пропускается.
///   MU_SNAPSHOTS=$PWD/.audit/snapshots/before swift test --filter UISnapshotTests
/// Окна создаются за пределами экрана, не активируются и не показываются на настоящем экране.
/// Настройки пользователя не пишутся: SwiftUI-представления получают отдельный UserDefaults suite (`defaultAppStorage`).
///
/// ЛИЧНЫЕ ДАННЫЕ. Страницы с моделью `.shared` читают данные этого Mac и рисовали бы их в PNG, поэтому такие разделы
/// пропущены (список и причины — `skippedSections`):
/// shots, cleanup, uninstaller, tasks, volume, meetings, windows — а также share, ai, music (сеть/внешние службы).
/// Снимается:
/// - все остальные разделы настроек и вкладки панели 🔧 (читают только настройки suite/раннера и состояние разрешений);
/// - «Мои снимки» (`shots-demo`) — на `ScreenshotLibrary(records:)` с демонстрационными записями, файлов пользователя нет;
/// - окно настроек (стартовый раздел «Общие» и по одному разделу из каждой группы боковой панели — без пропущенных),
///   «Что нового», витрина компонентов дизайн-системы (`components-gallery-*`).
/// Не снимаются: очередь запросов share (`ShareRequestQueueView` рисуется только через `queue.add`, который выводит
/// настоящую панель на экран), Toast (private), первый запуск (нет представления).
@MainActor
final class UISnapshotTests: XCTestCase {
    private static let skippedSections: [SettingsSection: String] = [
        .share: "при появлении проверяет relay по сети (probeRelay)",
        .ai: "при появлении запускает codex и claude (проверка входа); вместо этого есть settings-ai-demo",
        .music: "подключается к системному плееру (MediaRemote)",
        .shots: "показывает личные снимки пользователя (ScreenshotLibrary.shared); вместо этого есть shots-demo",
        .cleanup: "сканирует ~/Downloads, ~/.Trash и кэши (возможен запрос TCC)",
        .uninstaller: "показывает установленные программы этого Mac (модель .shared не подменить без правки логики)",
        .tasks: "показывает процессы этого Mac",
        .volume: "показывает запущенные программы и системный звук",
        .meetings: "читает папку записей встреч и модели Whisper",
        .windows: "показывает сохранённые раскладки окон пользователя",
    ]

    private var directory: URL!
    private var suite: UserDefaults!
    private let suiteName = "mac-utils.ui-snapshots"
    private var taken: [String] = []
    private var failures: [String] = []

    override func setUpWithError() throws {
        guard let path = ProcessInfo.processInfo.environment["MU_SNAPSHOTS"], !path.isEmpty else {
            throw XCTSkip("Задайте MU_SNAPSHOTS=<папка>, чтобы снять интерфейс")
        }
        directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        _ = NSApplication.shared
        // Все функции каталога включены (только в памяти, `register`): снимаются настоящие страницы, а не «Функция выключена».
        setAllFeatures(on: true)
    }

    private func setAllFeatures(on: Bool) {
        var values: [String: Any] = [:]
        for feature in FeatureGlue.catalog.features { for key in feature.keys { values[key] = on } }
        UserDefaults.standard.register(defaults: values)
        FeatureGlue.model.refresh()
    }

    /// Каталог «Функции», боковая панель и поиск — как на чистой установке: личное и часть прежних функций выключены.
    func testFeaturesCatalog() {
        setAllFeatures(on: true)
        var fresh: [String: Any] = [:]
        for feature in FeatureGlue.catalog.features where feature.ownsKey { fresh[feature.keys[0]] = feature.freshDefault }
        for key in [Pref.winKeys, Pref.downloadsSort] { fresh[key] = false }
        UserDefaults.standard.register(defaults: fresh)
        FeatureGlue.model.refresh()
        defer { setAllFeatures(on: true) }
        bothThemes("features-catalog", size: NSSize(width: 760, height: 2300)) { SettingsSectionPage(section: .features) }
        bothThemes("settings-window-features", size: DS.Size.settingsWindow, settle: 0.6) { SettingsView(selection: .features) }
        bothThemes("settings-window-search", size: DS.Size.settingsWindow, settle: 0.6) { SettingsView(selection: .features, query: "клавиши") }
        bothThemes("settings-feature-off", size: NSSize(width: 760, height: 520)) { SettingsSectionPage(section: .winKeys) }
        // Этап 2: окно «Включить и выполнить» (ссылка/«Команды» выключенной функции).
        if let meetings = FeatureGlue.catalog.feature("meetings"), let shelf = FeatureGlue.catalog.feature("shelf") {
            bothThemes("feature-gate", size: NSSize(width: 440, height: 210)) { FeatureGateView(feature: meetings, missing: [.microphone, .screenRecording]) }
            bothThemes("feature-gate-no-permissions", size: NSSize(width: 440, height: 190)) { FeatureGateView(feature: shelf) }
        }
        // Панель 🔧: вкладки выключенных функций («QR-коды», «Полка») не показываются, но в настройке вкладок сохраняются.
        UserDefaults.standard.register(defaults: [Pref.qr: false, Pref.dropShelf: false])
        FeatureGlue.model.refresh()
        let size = NSSize(width: DS.Size.popover.width, height: DS.Size.popover.height)
        suite.set(SettingsSection.screenshot.rawValue, forKey: Pref.toolsTab)
        suite.set(PanelTabs.value([.screenshot, .qr, .shelf, .annotate, .wellbeing, .monitor]), forKey: Pref.toolsPanelTabs)
        bothThemes("panel-features-off", size: size, settle: 0.6) { ToolsView(inPopover: true).frame(width: size.width, height: size.height) }
        // Этап 2: чистая установка — включено только «Основное»; «Общие» показывают разрешения только включённых.
        setAllFeatures(on: false)
        var basic: [String: Any] = [:]
        for id in FeatureList.recommendedFeatures { for key in FeatureGlue.catalog.feature(id)?.keys ?? [] { basic[key] = true } }
        UserDefaults.standard.register(defaults: basic)
        FeatureGlue.model.refresh()
        bothThemes("settings-general-fresh", size: NSSize(width: 760, height: 1000)) { SettingsSectionPage(section: .general) }
        bothThemes("settings-window-fresh", size: DS.Size.settingsWindow, settle: 0.6) { SettingsView(selection: .general) }
        // Этап 3: палитра «Поиск функций ⌃⌥⌘K» (разрешений «нет» — чтобы показать, что спросит macOS).
        let savedGranted = FeatureGlue.isGranted
        FeatureGlue.isGranted = { _ in false }
        defer { FeatureGlue.isGranted = savedGranted }
        let size3 = FeaturePaletteWindow.size
        bothThemes("palette-search", size: size3) { FeaturePaletteView(model: FeaturePaletteModel(query: "запись")) }
        let asking = FeaturePaletteModel(query: "встреч")
        asking.activate(.feature("meetings"))
        bothThemes("palette-permissions", size: size3) { FeaturePaletteView(model: asking) }
        bothThemes("palette-empty", size: size3) { FeaturePaletteView(model: FeaturePaletteModel()) }
        writeMenu("menu-fresh")
        // Меню человека, у которого включено больше: звонки, файлы, ПК, зима.
        var more: [String: Any] = [:]
        for id in ["qr", "annotate", "meetings", "textEditor", "videoPlayer", "wellbeing", "focus", "remote", "pc", "winter"] {
            for key in FeatureGlue.catalog.feature(id)?.keys ?? [] { more[key] = true }
        }
        UserDefaults.standard.register(defaults: more)
        FeatureGlue.model.refresh()
        writeMenu("menu-more")
    }

    /// Меню значка — системное `NSMenu`, офскрин его не нарисовать: снимок — текстом (заголовки, пункты, сочетания).
    private func writeMenu(_ name: String) {
        let lines = StatusMenu.build().items.map { item -> String in
            if item.isSeparatorItem { return "  ────────" }
            if item.isSectionHeader { return item.title }
            var line = "  " + item.title
            if !item.keyEquivalent.isEmpty {
                let mask = item.keyEquivalentModifierMask
                let mods = (mask.contains(.control) ? "⌃" : "") + (mask.contains(.option) ? "⌥" : "")
                    + (mask.contains(.shift) ? "⇧" : "") + (mask.contains(.command) ? "⌘" : "")
                line += "    " + mods + item.keyEquivalent.uppercased()
            }
            if item.submenu != nil { line += "  ›" }
            return line
        }
        guard let directory else { return }
        try? lines.joined(separator: "\n").write(to: directory.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
        taken.append("\(name).txt")
    }

    override func tearDown() {
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "; "))
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        if directory != nil {
            // По частям: одно длинное выражение компилятор CI не успевает вывести.
            var lines: [String] = ["# Снято", ""]
            lines += taken.map { "- \($0)" }
            lines += ["", "# Пропущено / проблемы", ""]
            lines += Self.skippedSections.map { (key: SettingsSection, value: String) -> String in "- \(key.rawValue): \(value)" }
            lines.append("- share-request: queue.add выводит настоящую панель на экран")
            lines.append("- toast: ToastView private в Core/Toast.swift")
            lines.append("- first-run: у первого запуска нет отдельного представления (только план FirstRun.plan)")
            lines += failures.map { "- \($0)" }
            let text: String = lines.joined(separator: "\n")
            try? text.write(to: directory.appendingPathComponent("INDEX.md"), atomically: true, encoding: String.Encoding.utf8)
        }
    }

    // MARK: рендер

    private func render<V: View>(_ view: V, size: NSSize, name: String, dark: Bool, settle: TimeInterval = 0.3) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        // Окно снимка не становится ключевым: без `.key` контролы рисуются «не в фокусе».
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).defaultAppStorage(suite)
            .environment(\.controlActiveState, .key))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none  // показ/закрытие без анимации: вне экрана она не кончается и навсегда занимает поток GCD
        window.appearance = appearance
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        host.layoutSubtreeIfNeeded()

        defer {
            window.contentView = nil
            window.close()
        }
        guard let cache = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            failures.append("\(name): нет bitmap"); return
        }
        host.cacheDisplay(in: host.bounds, to: cache)

        // Прозрачные места SwiftUI заливаем фоном окна в нужной теме.
        guard let final = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: cache.pixelsWide, pixelsHigh: cache.pixelsHigh,
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: final) else {
            failures.append("\(name): нет контекста"); return
        }
        let rect = NSRect(x: 0, y: 0, width: CGFloat(cache.pixelsWide), height: CGFloat(cache.pixelsHigh))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        appearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            rect.fill()
        }
        cache.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()

        guard let png = final.representation(using: .png, properties: [:]), png.count > 500 else {
            failures.append("\(name): PNG пустой"); return
        }
        let file = directory.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
        do { try png.write(to: file) } catch { failures.append("\(name): \(error.localizedDescription)"); return }
        if Self.isUniform(final), settle < 1 {
            // Ленивые контейнеры (LazyVGrid) иногда не успевают построиться — повторяем с большей паузой.
            render(view, size: size, name: name, dark: dark, settle: 1.5)
            return
        }
        if Self.isUniform(final) { failures.append("\(name)-\(dark ? "dark" : "light"): все пиксели одного цвета") }
        taken.append(file.lastPathComponent)
    }

    private static func isUniform(_ rep: NSBitmapImageRep) -> Bool {
        guard let data = rep.bitmapData else { return true }
        let bytesPerPixel = rep.bitsPerPixel / 8
        let first = Array(UnsafeBufferPointer(start: data, count: bytesPerPixel))
        for y in 0..<rep.pixelsHigh {
            let row = data + y * rep.bytesPerRow
            for x in 0..<rep.pixelsWide {
                let p = row + x * bytesPerPixel
                for i in 0..<bytesPerPixel where p[i] != first[i] { return false }
            }
        }
        return true
    }

    private func bothThemes<V: View>(_ name: String, size: NSSize, settle: TimeInterval = 0.3, _ view: () -> V) {
        for dark in [false, true] { render(view(), size: size, name: name, dark: dark, settle: settle) }
    }

    // MARK: снимки

    func testSettingsPages() {
        for section in SettingsSection.allCases where Self.skippedSections[section] == nil {
            bothThemes("settings-\(section.rawValue)", size: NSSize(width: 760, height: 620)) {
                SettingsSectionPage(section: section)
            }
        }
    }

    /// Языки: шаг «Язык» по-украински (язык системы — uk), окно для обновившихся
    /// (до выбора — по-русски), «Общие» → «Язык интерфейса» после переключения на English, с плашкой перезапуска.
    func testLanguageChoice() throws {
        let saved = MUL10n.language
        defer { MUL10n.language = saved }
        MUL10n.language = .uk
        bothThemes("onboarding-0-language", size: DS.Size.settingsWindow) {
            OnboardingContent(step: .language, language: .uk,
                              systemLanguage: .uk, accessibility: .needed, screenRecording: .needed, microphone: .needed)
        }
        MUL10n.language = .ru
        bothThemes("language-choice-update", size: NSSize(width: 620, height: 470)) {
            LanguageChoiceView(system: .uk, selection: .uk, keep: {}, proceed: { _ in })
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName + ".language"))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName + ".language") }
        let model = LanguageModel(defaults: defaults)
        model.start(freshInstall: false, perApp: ["ru"], system: ["uk"])
        model.choose(.en, fromSettings: true)
        bothThemes("settings-general-language", size: NSSize(width: 760, height: 420)) {
            SettingsPage(.general) { LanguageSettingsSection(model: model) }
        }
    }

    /// Ключевые экраны на трёх языках (этап 7). Изначально — этап 1 «Оболочка»: меню 🔧 (текстом), окно Параметров («Общие»), палитра ⌃⌥⌘K, вводные шаги («Наборы»)
    /// и «Что нового» — по-украински и по-английски. Страницы разделов переводятся на этапе 2 и пока частично русские.
    func testShellLanguages() {
        let saved = MUL10n.language, savedLocalize = FeatureText.localize
        defer { MUL10n.language = saved; FeatureText.localize = savedLocalize }
        FeatureText.localize = { MUL10n.text($0, bundle: "MacUtils_MacUtils") }
        let savedGranted = FeatureGlue.isGranted
        FeatureGlue.isGranted = { _ in false }
        defer { FeatureGlue.isGranted = savedGranted }
        let queries: [AppLanguage: String] = [.uk: "запис", .en: "record", .ru: "запись"]
        for language in AppLanguage.allCases {
            MUL10n.language = language
            // Даты в SwiftUI берут `\.locale` из модели окна (`followsAppLanguage`).
            LanguageModel.shared.preview(language)
            let tag = language.code
            writeMenu("menu-\(tag)")
            bothThemes("settings-window-general-\(tag)", size: DS.Size.settingsWindow, settle: 0.6) { SettingsView(selection: .general) }
            bothThemes("settings-window-search-\(tag)", size: DS.Size.settingsWindow, settle: 0.6) {
                SettingsView(selection: .general, query: queries[language] ?? "")
            }
            let size = FeaturePaletteWindow.size
            bothThemes("palette-search-\(tag)", size: size) { FeaturePaletteView(model: FeaturePaletteModel(query: queries[language] ?? "")) }
            let asking = FeaturePaletteModel(query: "")
            asking.activate(.feature("meetings"))
            bothThemes("palette-permissions-\(tag)", size: size) { FeaturePaletteView(model: asking) }
            bothThemes("palette-empty-\(tag)", size: size) { FeaturePaletteView(model: FeaturePaletteModel()) }
            bothThemes("onboarding-presets-\(tag)", size: DS.Size.settingsWindow) {
                OnboardingContent(step: .presets, language: language,
                                  systemLanguage: language, accessibility: .needed, screenRecording: .needed, microphone: .needed)
            }
            bothThemes("onboarding-permissions-\(tag)", size: DS.Size.settingsWindow) {
                OnboardingContent(step: .permissions, language: language,
                                  systemLanguage: language, accessibility: .needed, screenRecording: .granted, microphone: .needed)
            }
            bothThemes("whats-new-\(tag)", size: NSSize(width: 520, height: 560)) { WhatsNewView() }
        }
    }

    /// «Общие» с переключателем темы (строка «Тема»), по-русски, светлая и тёмная.
    func testGeneralThemeRow() {
        let saved = MUL10n.language
        defer { MUL10n.language = saved }
        MUL10n.language = .ru
        bothThemes("page-general-theme-ru", size: NSSize(width: 760, height: 1000)) {
            SettingsSectionPage(section: .general)
        }
    }

    /// Языки, этап 2 «Страницы Параметров»: несколько страниц целиком по-украински и по-английски.
    func testSettingsPagesLanguages() {
        let saved = MUL10n.language, savedLocalize = FeatureText.localize
        defer { MUL10n.language = saved; FeatureText.localize = savedLocalize }
        FeatureText.localize = { MUL10n.text($0, bundle: "MacUtils_MacUtils") }
        let pages: [(SettingsSection, CGFloat)] = [(.general, 1400), (.screenshot, 1500), (.wellbeing, 1300), (.layout, 1000), (.dock, 700)]
        for language in [AppLanguage.uk, .en] {
            MUL10n.language = language
            for (section, height) in pages {
                bothThemes("page-\(section.rawValue)-\(language.code)", size: NSSize(width: 760, height: height)) {
                    SettingsSectionPage(section: section)
                }
            }
        }
    }

    /// «Windows-ПК» (строка клавиатуры рядом с MU Link) и подстраница «Клавиатура Mac в Moonlight» (MOON-2).
    func testPCKeyboardPages() {
        bothThemes("settings-pc-keys", size: NSSize(width: 760, height: 3150)) { PCPage(showKeys: true) }
        bothThemes("settings-window-pc", size: DS.Size.settingsWindow, settle: 0.6) { SettingsView(selection: .pc) }
    }

    /// ДБЖ на ПК (MOON-7): окно «Пропал свет» (заряд известен, ДБЖ не сообщает заряд, батарея садится) и подстраница
    /// настроек. Только показ — кнопок выключения нет.
    func testPCPowerOutageAndSettings() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let viewPower = UPSSnapshot(reading: UPSReading(source: .battery, percent: 80, minutesLeft: 25, via: .viewpower, onBatterySec: 75),
                                    receivedAt: t0, online: true, pcName: "Рабочий ПК")
        let noCharge = UPSSnapshot(reading: UPSReading(source: .battery, via: .nut, onBatterySec: 133), receivedAt: t0, online: true,
                                   pcName: "Рабочий ПК")
        let low = UPSSnapshot(reading: UPSReading(source: .battery, percent: 12, minutesLeft: 3, via: .viewpower, onBatterySec: 540, low: true),
                              receivedAt: t0, online: true, pcName: "Рабочий ПК")
        let size = NSSize(width: 436, height: 280)
        bothThemes("pc-power-outage-viewpower", size: size) { PowerOutageCard(snapshot: viewPower, now: t0) }
        bothThemes("pc-power-outage-no-charge", size: size) { PowerOutageCard(snapshot: noCharge, now: t0) }
        bothThemes("pc-power-outage-low", size: size) { PowerOutageCard(snapshot: low, now: t0) }
        let ac = UPSSnapshot(reading: UPSReading(source: .ac, via: .viewpower), receivedAt: t0, online: true, pcName: "Рабочий ПК")
        PCPowerService.shared.setForSnapshots(ac, now: t0)
        bothThemes("settings-pc-power", size: NSSize(width: 760, height: 900)) { PCPage(showPower: true) }
        PCPowerService.shared.setForSnapshots(nil, now: t0)
        bothThemes("settings-pc-power-offline", size: NSSize(width: 760, height: 900)) { PCPage(showPower: true) }
    }

    /// Общий буфер (MOON-1): блок на странице «Windows-ПК» — включён с записями «Буфер с ПК» и выключен.
    func testPCClipboardCard() {
        let pb = SnapshotPasteboard()
        let service = PCClipboardService(pasteboard: pb)
        service.update(pcReady: true, streamOpen: true)
        service.stopPollingForTests()
        _ = service.receiveText("https://example.com/orders/224")
        _ = service.receiveText("SELECT * FROM orders WHERE status = 'new';")
        bothThemes("pc-clipboard-card", size: NSSize(width: 760, height: 560)) {
            ScrollView { VStack(alignment: .leading) { GroupLabel("Между Mac и ПК"); PCClipboardCard(service: service) }.padding(32) }
                .background(Color.dsBg)
        }
        service.update(pcReady: false, streamOpen: false)
    }

    /// Ссылки на ПК (MOON-5): блок без связанного ПК (как у всех до связи).
    func testPCLinksCard() {
        bothThemes("pc-links-card", size: NSSize(width: 760, height: 220)) {
            ScrollView { PCLinksCard(service: PCLinkService.shared).padding(32) }.background(Color.dsBg)
        }
        // ПК связан, но не на связи: поле и подсказка «Открыть, когда вернётся».
        let linked = PCLinkService(defaults: UserDefaults(suiteName: "pc-links-snapshot")!)
        linked.update(linked: true, online: false)
        bothThemes("pc-links-card-linked", size: NSSize(width: 760, height: 300)) {
            ScrollView { PCLinksCard(service: linked).padding(32) }.background(Color.dsBg)
        }
    }

    /// Горячие клавиши целиком: внизу — переключатель «Открывать Finder сочетанием ⌘E» с подсказкой.
    func testHotKeysPage() {
        bothThemes("settings-hotKeys-full", size: NSSize(width: 760, height: 3000)) { HotKeysPage() }
    }

    /// «Windows-ПК → Клавиатура» целиком (тест 321925a): ⌘Q → Alt+F4, ⌘Tab → программы Mac, ⌥Tab → Alt+Tab на ПК.
    func testMoonlightKeysPage() {
        // Языки, этап 6b: MU_SNAPSHOT_LANG=uk|en — та же страница на другом языке (подписи замен из MUMoonlightKeys).
        let savedLanguage = MUL10n.language
        defer { MUL10n.language = savedLanguage }
        if let code = ProcessInfo.processInfo.environment["MU_SNAPSHOT_LANG"], let language = AppLanguage(rawValue: code) { MUL10n.language = language }
        bothThemes("moonlight-keys-page", size: NSSize(width: 760, height: 3400)) { MoonlightKeysPage(back: {}) }
    }

    func testSettingsWindowWithSidebar() {
        // Окно настроек целиком — только стартовый раздел «Общие»: переключение разделов в боковой панели требует кликов.
        bothThemes("settings-window", size: DS.Size.settingsWindow, settle: 0.6) { SettingsView() }
    }

    /// Окно с выбранным разделом в каждой группе боковой панели (кроме «Основного» — оно в `settings-window`).
    /// Разделы — без сети и личных данных.
    func testSettingsWindowPerGroup() {
        let shown: [(SettingsGroup, SettingsSection)] = [(.capture, .qr), (.windowsInput, .switcher), (.files, .shelf), (.focus, .wellbeing)]
        for (group, section) in shown {
            XCTAssertNil(Self.skippedSections[section], "\(section) пропускается — снимать нельзя")
            XCTAssertEqual(section.group, group)
            bothThemes("settings-window-\(group.rawValue)", size: DS.Size.settingsWindow, settle: 0.6) { SettingsView(selection: section) }
        }
    }

    /// Витрина компонентов Graphite: сверка с концептом (`.audit/concept/Settings*.dc.html`, `Popover*`, `Onboarding*`).
    func testComponentsGallery() {
        bothThemes("components-gallery-settings", size: NSSize(width: 790, height: 2100), settle: 0.8) { ComponentsGallery(part: .settings) }
        bothThemes("components-gallery-surfaces", size: NSSize(width: 1000, height: 1300), settle: 0.8) { ComponentsGallery(part: .surfaces) }
        bothThemes("components-gallery-ribbon", size: NSSize(width: 1000, height: 900), settle: 0.8) { ComponentsGallery(part: .ribbon) }
    }

    /// 1.6.6: «Не засыпать» — выключено и включено (демо: осталось 2 ч 15 мин), в узкой и обычной ширине.
    func testKeepAwakeRow() {
        for width in [DS.Size.popover.width, 420] {
            bothThemes("keep-awake-\(Int(width))", size: NSSize(width: width, height: 260), settle: 0.4) {
                VStack(spacing: DS.Space.m) {
                    ListCard { KeepAwakeRow() }
                    ListCard { KeepAwakeRow(demoRemaining: 2 * 3_600 + 15 * 60) }
                    Text(KeepAwakeRow.note).font(DS.Font.rowSub).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
                }
                .padding(DS.Space.l)
                .frame(width: width, height: 260, alignment: .top)
                .background(Color.dsPanel)
            }
        }
    }

    /// Панель в строке меню (концепт `Popover*.dc.html`): вкладки разделов, размер — как у поповера.
    func testMenuBarPanelTabs() {
        let size = NSSize(width: DS.Size.popover.width, height: DS.Size.popover.height)
        let others = PanelTabs.sections(PanelTabs.defaultValue).filter { Self.skippedSections[$0] == nil }
        // Сохранённая «Главная» (1.6.6 её убрала) → первая вкладка; ряд показательный: разделы по умолчанию
        // в основном личные и в снимках пропускаются.
        suite.set("home", forKey: Pref.toolsTab)
        suite.set(PanelTabs.value([.screenshot, .shelf, .qr, .annotate, .wellbeing, .monitor]), forKey: Pref.toolsPanelTabs)
        bothThemes("panel-from-home", size: size, settle: 0.6) { ToolsView(inPopover: true).frame(width: size.width, height: size.height) }
        for section in PanelTabs.available where Self.skippedSections[section] == nil {
            suite.set(section.rawValue, forKey: Pref.toolsTab)
            suite.set(PanelTabs.value([section] + others.filter { $0 != section }), forKey: Pref.toolsPanelTabs)
            bothThemes("panel-\(section.rawValue)", size: size) {
                ToolsView(inPopover: true).frame(width: size.width, height: size.height)
            }
        }
    }

    /// 1.6.1: вкладка «Трансляция» в поповере (в том числе узком, 420) и в окне «Инструменты» — демо без сети и личного ID.
    func testShareTabDemo() {
        suite.set(SettingsSection.share.rawValue, forKey: Pref.toolsTab)
        suite.set(PanelTabs.value([.share, .screenshot, .monitor]), forKey: Pref.toolsPanelTabs)
        for width in [DS.Size.popover.width, 420] {
            let size = NSSize(width: width, height: DS.Size.popover.height)
            bothThemes("panel-share-demo-\(Int(width))", size: size, settle: 0.6) {
                ToolsView(inPopover: true).frame(width: size.width, height: size.height).environment(\.uiDemo, true)
            }
        }
        // Вся вкладка целиком в узкой панели: история, звук, ссылка для Windows, сервер.
        bothThemes("panel-share-demo-420-full", size: NSSize(width: 420, height: 1700), settle: 0.6) {
            ScreenSharePage(compact: true, demo: true).padding(.horizontal, 6)
        }
        bothThemes("tools-window-share-demo", size: NSSize(width: 1000, height: 660), settle: 0.6) {
            ToolsView().environment(\.uiDemo, true)
        }
    }

    /// 1.6.1: окно «Инструменты» — ряд вкладок без «Главной» и без кнопок шапки; сохранённая «Главная» → первая вкладка;
    /// минимальный размер окна — содержимое вписывается.
    func testToolsWindow() {
        suite.set(PanelTabs.value([.screenshot, .shelf, .qr, .wellbeing, .monitor]), forKey: Pref.toolsPanelTabs)
        suite.set("home", forKey: Pref.toolsTab)
        bothThemes("tools-window-from-home", size: NSSize(width: 1000, height: 660), settle: 0.6) { ToolsView() }
        for section in [SettingsSection.shelf, .qr, .wellbeing, .monitor] {
            suite.set(section.rawValue, forKey: Pref.toolsTab)
            bothThemes("tools-window-\(section.rawValue)", size: NSSize(width: 1000, height: 660), settle: 0.6) { ToolsView() }
        }
        suite.set(SettingsSection.screenshot.rawValue, forKey: Pref.toolsTab)
        bothThemes("tools-window-min-screenshot", size: NSSize(width: 760, height: 520), settle: 0.6) { ToolsView() }
    }

    /// Языки, этап 6c: панель 🔧, окно «Инструменты» (Монитор) и страница «Ввод текста» на uk и en.
    func testToolsLanguages() {
        let saved = MUL10n.language, savedLocalize = FeatureText.localize
        defer { MUL10n.language = saved; FeatureText.localize = savedLocalize }
        FeatureText.localize = { MUL10n.text($0, bundle: "MacUtils_MacUtils") }
        let popover = NSSize(width: DS.Size.popover.width, height: DS.Size.popover.height)
        for language in [AppLanguage.uk, .en] {
            MUL10n.language = language
            suite.set(PanelTabs.value([.qr, .monitor, .shelf, .wellbeing]), forKey: Pref.toolsPanelTabs)
            suite.set(SettingsSection.qr.rawValue, forKey: Pref.toolsTab)
            bothThemes("panel-qr-\(language.code)", size: popover, settle: 0.6) {
                ToolsView(inPopover: true).frame(width: popover.width, height: popover.height)
            }
            suite.set(SettingsSection.monitor.rawValue, forKey: Pref.toolsTab)
            bothThemes("tools-window-monitor-\(language.code)", size: NSSize(width: 1000, height: 660), settle: 0.6) { ToolsView() }
            bothThemes("page-textInput-\(language.code)", size: NSSize(width: 760, height: 1000)) {
                SettingsSectionPage(section: .textInput)
            }
        }
    }

    func testShotsLibraryWithDemoRecords() {
        let now = Date()
        let demo = ["Safari", "Xcode", "Terminal", "Figma", "Notes", "Mail"].enumerated().map { index, app in
            ShotRecord(path: "/nonexistent/demo/Демо-снимок-\(index + 1).png",
                       date: now.addingTimeInterval(-Double(index) * 3_600), app: app, text: "Демонстрационная запись \(index + 1)")
        }
        let library = ScreenshotLibrary(records: demo)
        bothThemes("shots-demo", size: NSSize(width: 760, height: 620)) { ScreenshotLibraryView(library: library) }
        bothThemes("shots-demo-panel", size: NSSize(width: 420, height: 520)) { ScreenshotLibraryView(library: library, compact: true) }
    }

    /// Языки, этап 3 «Снимки, окна, мелкие функции»: библиотека снимков, удаление программ и панель «Вырезано» — по-украински и
    /// по-английски, на демонстрационных данных.
    func testSmallToolsLanguages() {
        let saved = MUL10n.language
        defer { MUL10n.language = saved }
        let now = Date()
        let demo = ["Safari", "Xcode", "Terminal"].enumerated().map { index, app in
            ShotRecord(path: "/nonexistent/demo/Demo-\(index + 1).png", date: now.addingTimeInterval(-Double(index) * 3_600), app: app,
                       text: "Demo \(index + 1)")
        }
        let apps = ["Demo Browser", "Demo Editor", "Demo Player"].map {
            InstalledApp(demoName: $0, bundleID: "com.example.\($0.lowercased().replacingOccurrences(of: " ", with: "-"))")
        }
        let selected = apps[1]
        let base = URL(fileURLWithPath: "/demo/Library")
        let leftovers = [
            Leftover(url: selected.url, group: "Приложение", kind: .app, shared: false, needsAdmin: false, sizeUnknown: false),
            Leftover(url: base.appendingPathComponent("Application Support/Demo Editor"), group: "Данные приложения", kind: .file,
                     shared: false, needsAdmin: false, sizeUnknown: false),
            Leftover(url: base.appendingPathComponent("Caches/com.example.demo-editor"), group: "Кэш", kind: .file, shared: false,
                     needsAdmin: true, sizeUnknown: false),
            Leftover(url: base.appendingPathComponent("Preferences/com.example.demo-editor.plist"), group: "Настройки", kind: .file,
                     shared: true, needsAdmin: false, sizeUnknown: false),
        ]
        let sizes = Dictionary(uniqueKeysWithValues: leftovers.enumerated().map { ($1.url, Int64(($0 + 1) * 40 << 20)) })
        let appSizes = Dictionary(uniqueKeysWithValues: apps.enumerated().map { ($1.url, Int64(($0 + 2) * 90 << 20)) })
        let model = UninstallerModel.demo(apps: apps, appSizes: appSizes, selected: selected, leftovers: leftovers, sizes: sizes)
        let files = (1...5).map { URL(fileURLWithPath: "/demo/Folder/File \($0).txt") }
        for language in [AppLanguage.uk, .en] {
            MUL10n.language = language
            let tag = language.code
            let library = ScreenshotLibrary(records: demo)
            bothThemes("stage3-shots-\(tag)", size: NSSize(width: 760, height: 520)) { ScreenshotLibraryView(library: library) }
            bothThemes("stage3-uninstaller-\(tag)", size: NSSize(width: 760, height: 620)) { UninstallerPage(compact: false, model: model) }
            bothThemes("stage3-cut-panel-\(tag)", size: NSSize(width: 320, height: 220)) { CutPanelContent(items: files) }
        }
    }

    /// Группа «Файлы и система»: страницы-инструменты на демонстрационных моделях (система и личные данные не читаются).
    func testFilesAndSystemToolsDemo() {
        let apps = ["Demo Browser", "Demo Editor", "Demo Notes", "Demo Player"].map {
            InstalledApp(demoName: $0, bundleID: "com.example.\($0.lowercased().replacingOccurrences(of: " ", with: "-"))")
        }
        let selected = apps[1]
        let base = URL(fileURLWithPath: "/demo/Library")
        let leftovers = [
            Leftover(url: selected.url, group: "Приложение", kind: .app, shared: false, needsAdmin: false, sizeUnknown: false),
            Leftover(url: base.appendingPathComponent("Application Support/Demo Editor"), group: "Данные", kind: .file, shared: false, needsAdmin: false, sizeUnknown: false),
            Leftover(url: base.appendingPathComponent("Caches/com.example.demo-editor"), group: "Данные", kind: .file, shared: false, needsAdmin: false, sizeUnknown: false),
            Leftover(url: base.appendingPathComponent("Preferences/com.example.demo-editor.plist"), group: "Настройки", kind: .file, shared: true, needsAdmin: false, sizeUnknown: false),
        ]
        let sizes = Dictionary(uniqueKeysWithValues: leftovers.enumerated().map { ($1.url, Int64(($0 + 1) * 40 << 20)) })
        let appSizes = Dictionary(uniqueKeysWithValues: apps.enumerated().map { ($1.url, Int64(($0 + 2) * 90 << 20)) })
        let withDetails = UninstallerModel.demo(apps: apps, appSizes: appSizes, selected: selected, leftovers: leftovers, sizes: sizes)
        let listOnly = UninstallerModel.demo(apps: apps, appSizes: appSizes, selected: nil, leftovers: [], sizes: [:])
        bothThemes("files-uninstaller-demo", size: NSSize(width: 760, height: 620)) { UninstallerPage(compact: false, model: withDetails) }
        bothThemes("files-uninstaller-demo-empty", size: NSSize(width: 760, height: 620)) { UninstallerPage(compact: false, model: listOnly) }
        bothThemes("files-uninstaller-demo-panel", size: NSSize(width: 420, height: 520)) { UninstallerPage(compact: true, model: listOnly) }
        bothThemes("files-uninstaller-demo-panel-details", size: NSSize(width: 420, height: 520)) { UninstallerPage(compact: true, model: withDetails) }

        let cleanup = DiskCleanupModel.demo()
        bothThemes("files-cleanup-demo", size: NSSize(width: 760, height: 620)) { DiskCleanupView(model: cleanup) }
        bothThemes("files-cleanup-demo-panel", size: NSSize(width: 420, height: 520)) { DiskCleanupView(model: cleanup, compact: true) }

        let tasks = TaskManagerModel.demo()
        bothThemes("files-tasks-demo", size: NSSize(width: 760, height: 620)) { TaskManagerView(model: tasks) }
        bothThemes("files-tasks-demo-panel", size: NSSize(width: 420, height: 520)) { TaskManagerView(model: tasks, compact: true) }

        let monitor = SystemMonitorModel.demo()
        bothThemes("files-monitor-demo", size: NSSize(width: 760, height: 620)) { SystemMonitorView(model: monitor) }
        bothThemes("files-monitor-demo-panel", size: NSSize(width: 420, height: 520)) { SystemMonitorView(model: monitor, compact: true) }
    }

    /// Виджеты Dock: полоса, карточки, вытащенное окно и настройка. Картинки условные, экран не снимается.
    func testDockWidgets() throws {
        let name = "UISnapshotTests.widgets.\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var system = MiniWindowSystem()
        system.canCapture = { true }
        system.windows = { _ in [] }
        let center = DockWidgetsCenter(store: DockWidgetStore(defaults), system: system), source = DemoMonitorSource()
        center.isDockRunning = { false }
        center.changed = {}
        center.noteWindows = {}
        center.monitor.source = source
        func window(_ id: CGWindowID, _ app: String, _ title: String) -> DockWidgetWindow {
            DockWidgetWindow(id: id, pid: 10, bundleID: "demo.\(app)", appName: app, title: title, frame: CGRect(x: 0, y: 0, width: 960, height: 600), isOnScreen: true)
        }
        let windows = [window(1, "Terminal", "Build"), window(2, "Safari", "Release checklist"), window(3, "Notes", "Plan")]
        let first = try XCTUnwrap(center.add(windows[0]))
        center.add(windows[1])
        center.settings.windows[0].crop = CGRect(x: 0.1, y: 0.15, width: 0.6, height: 0.5)
        center.settings.monitor.readings = [.cpu, .memory, .internetPing, .temperature, .download, .upload]
        let image = try XCTUnwrap(Self.demoWindow()), tile = try XCTUnwrap(center.tiles[first])
        tile.picture.set(try XCTUnwrap(Self.surface(image)))
        center.monitor.watch(Set(MonitorReading.allCases), period: 2)
        center.monitor.watchTop(true)

        for (name, load) in [("rings", 0.05), ("rings-high", 0.93)] {
            source.load = load
            source.step()
            bothThemes("dock-widgets-\(name)", size: NSSize(width: 620, height: 80)) {
                center.view(display: 1, placement: .bottom, baseSize: 48, iconSize: 48, hasTrash: true, hidesTips: false).padding(8).background(Color.dsPanel)
            }
        }
        // Все виды мест: кольца, сеть, слова; большие значки.
        center.settings.monitor.readings = [.battery, .internetPing, .upload, .disk, .top, .thermal]
        bothThemes("dock-widgets-words", size: NSSize(width: 760, height: 100)) {
            center.view(display: 1, placement: .bottom, baseSize: 64, iconSize: 64, hasTrash: true, hidesTips: false).padding(8).background(Color.dsPanel)
        }
        center.settings.monitor.readings = [.cpu, .memory, .internetPing, .download, .upload]
        bothThemes("dock-widgets-side", size: NSSize(width: 80, height: 420)) {
            center.view(display: 1, placement: .left, baseSize: 48, iconSize: 48, hasTrash: true, hidesTips: false).padding(8).background(Color.dsPanel)
        }
        // «Музыка»: четыре состояния плитки и карточки, сбоку плитка та же.
        let music = DemoMusicSource()
        music.artwork = NSImage(cgImage: image, size: NSSize(width: 480, height: 300))
        center.music.source = music
        center.settings.music = true
        center.settings.monitor.readings = [.cpu, .memory]
        center.music.watch(.on)
        for (name, kind) in [("playing", MusicState.Kind.playing), ("paused", .paused), ("last", .last), ("empty", .empty)] {
            music.set(kind)
            bothThemes("dock-widgets-music-\(name)", size: NSSize(width: 560, height: 240)) {
                VStack {
                    MusicCardView(model: center.music)
                    center.view(display: 1, placement: .bottom, baseSize: 48, iconSize: 48, hasTrash: true, hidesTips: false).padding(8).background(Color.dsPanel)
                }
            }
        }
        music.artwork = nil
        music.set(.playing)
        bothThemes("dock-widgets-music-side", size: NSSize(width: 80, height: 420)) {
            center.view(display: 1, placement: .left, baseSize: 48, iconSize: 48, hasTrash: true, hidesTips: false).padding(8).background(Color.dsPanel)
        }
        bothThemes("dock-widgets-card", size: NSSize(width: 360, height: 290)) {
            MiniWindowCardView(tile: tile, picture: CGSize(width: 304, height: 190), pull: {}, choose: {})
        }
        bothThemes("dock-widgets-top", size: NSSize(width: 280, height: 200)) { MonitorCardView(model: center.monitor) {} }
        bothThemes("dock-widgets-popout", size: NSSize(width: 360, height: 260)) { MiniWindowPopoutView(tile: tile, open: {}, back: {}) }
        let notice = WidgetNotice.Message(.noPermission)
        bothThemes("dock-widgets-notice", size: NSSize(width: 620, height: 90)) { ToastCard(text: notice.text, symbol: notice.symbol, tint: .orange, actionTitle: notice.button, action: {}) }
        let editor = WidgetsEditorModel(center: center)
        bothThemes("dock-widgets-editor-empty", size: NSSize(width: 980, height: 640)) { WidgetsEditorView(model: editor, center: center) }
        editor.demo(windows: windows, pictures: [1: image, 2: image], preview: image, selected: first)
        bothThemes("dock-widgets-editor", size: NSSize(width: 980, height: 640)) { WidgetsEditorView(model: editor, center: center) }
        // Слежение: две рамки, красная плитка, окно убрано с экрана.
        editor.update { $0.signal = .changed; $0.watch = CGRect(x: 0.15, y: 0.2, width: 0.2, height: 0.15) }
        for (name, isRed, isParked) in [("red", true, false), ("parked", false, true), ("red-parked", true, true)] {
            tile.demo(isRed: isRed, isParked: isParked)
            for placement in [DockPlacement.bottom, .left] {
                bothThemes("dock-widgets-\(name)-\(placement.rawValue)", size: placement == .bottom ? NSSize(width: 560, height: 90) : NSSize(width: 90, height: 420)) {
                    center.view(display: 1, placement: placement, baseSize: 48, iconSize: 48, hasTrash: true, hidesTips: false).padding(8).background(Color.dsPanel)
                }
            }
        }
        bothThemes("dock-widgets-editor-watch", size: NSSize(width: 980, height: 640)) { WidgetsEditorView(model: editor, center: center) }
        editor.tab = .monitor
        bothThemes("dock-widgets-editor-monitor", size: NSSize(width: 980, height: 640)) { WidgetsEditorView(model: editor, center: center) }
        editor.tab = .music
        bothThemes("dock-widgets-editor-music", size: NSSize(width: 980, height: 640)) { WidgetsEditorView(model: editor, center: center) }
    }

    private final class DemoMusicSource: MusicSource {
        var isRunning: Bool { true }
        func watchPlayer(_ onChange: @escaping @MainActor () -> Void) {}
        private(set) var state = MusicState()
        var artwork: NSImage?
        private var onChange: @MainActor () -> Void = {}
        func set(_ kind: MusicState.Kind) {
            state = MusicState(kind: kind, title: "Quiet Harbour and a very long title", subtitle: "Northern Shore", duration: 221, elapsed: 84, receivedAt: Date())
            onChange()
        }
        func watch(_ mode: MusicModel.Mode, onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }
        func press() {}
        func previous() {}
        func next() {}
        func seek(to seconds: Double) {}
    }

    private final class DemoMonitorSource: MonitorSource {
        private var onChange: @MainActor () -> Void = {}
        var load = 0.05
        let top = [MonitorTopApp(name: "Xcode", load: "212 %"), MonitorTopApp(name: "Safari", load: "34 %"), MonitorTopApp(name: "Notes", load: "3 %")]
        func isAvailable(_ reading: MonitorReading) -> Bool { !reading.needsPC }
        func watch(_ readings: Set<MonitorReading>, period: Int, onChange: @escaping @MainActor () -> Void) { if !readings.isEmpty { self.onChange = onChange } }
        func watchTop(_ isOn: Bool) {}
        func openTaskManager() {}
        func step() { onChange() }
        func value(_ reading: MonitorReading) -> MonitorValue? {
            switch reading {
            case .cpu, .gpu: return MonitorValue(percent(load), fraction: load)
            case .memory: return MonitorValue(percent(load > 0.8 ? 0.88 : 0.67), fraction: load > 0.8 ? 0.88 : 0.67)
            case .battery: return MonitorValue(percent(0.78), fraction: 0.78, isCharging: true)
            case .temperature: return MonitorValue("62°", number: 62)
            case .download, .upload: return MonitorValue(speed(reading == .download ? 3_200_000 : 400_000))
            case .disk, .compressed: return MonitorValue(bytes(210 << 30))
            case .uptime: return MonitorValue(MacUtils.L("%lld д %lld ч", 3, 4))
            case .top: return MonitorValue("Xcode")
            case .thermal: return MonitorValue(SystemMonitorModel.text(.nominal))
            case .internetPing, .pcPing, .pcPower: return MonitorValue(MacUtils.L("%lld мс", 18), number: 18)
            }
        }
    }

    private static func demoWindow() -> CGImage? {
        let size = CGSize(width: 480, height: 300)
        guard let context = CGContext(data: nil, width: 480, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 0.12, green: 0.14, blue: 0.2, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        for line in 0..<12 {
            context.setFillColor(CGColor(red: line % 3 == 0 ? 0.4 : 0.7, green: 0.8, blue: 0.6, alpha: 1))
            context.fill(CGRect(x: 24, y: 270 - line * 22, width: 120 + line * 53 % 260, height: 8))
        }
        return context.makeImage()
    }

    private static func surface(_ image: CGImage) -> IOSurface? {
        guard let surface = IOSurface(properties: [.width: image.width, .height: image.height, .bytesPerElement: 4, .pixelFormat: UInt32(0x42475241)]) else { return nil }
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        CGContext(data: surface.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?
            .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return surface
    }

    /// Волна 2, исполнитель Ж: Capture, Switcher, первый запуск, обновление и «Что нового», QR, полка, вырезание, шпаргалка.
    /// Только готовые значения (без моделей, без системы, без личных данных); окон на экране нет.
    func testCaptureSwitcherOnboardingUpdateOverlays() {
        // Capture: рамка выделения, плашка размера и панель инструментов поверх «снимка» (условный фон).
        bothThemes("capture-selection", size: NSSize(width: 1100, height: 560)) { CapturePreview() }

        // Switcher: четыре карточки, первая выбрана.
        let names = ["Safari", "Xcode", "Finder", "Telegram"]
        let symbols = ["safari", "hammer", "folder", "paperplane"]
        let items = names.enumerated().map { index, name in
            SwitcherItem(id: "demo-\(index)", app: NSRunningApplication.current, appName: name, title: name,
                         icon: NSImage(systemSymbolName: symbols[index], accessibilityDescription: name) ?? NSImage(),
                         windowID: CGWindowID(900 + index), axWindow: nil, isMinimized: false)
        }
        let previews = Dictionary(uniqueKeysWithValues: items.enumerated().map { index, item in
            (item.windowID!, Self.gradientImage(hue: CGFloat(index) / 5 + 0.55, size: NSSize(width: 260, height: 160)))
        })
        bothThemes("switcher-main", size: NSSize(width: 960, height: 280)) {
            SwitcherContent(items: items, selected: 0, previews: previews, showPreviews: true, maxWidth: 940)
        }
        bothThemes("switcher-icons", size: NSSize(width: 520, height: 180)) {
            SwitcherContent(items: items, selected: 1, previews: [:], showPreviews: false, maxWidth: 500)
        }

        // Первый запуск: наборы («Основное» отмечено заранее) и разрешения только для выбранного.
        bothThemes("onboarding-1-presets", size: DS.Size.settingsWindow) {
            OnboardingContent(step: .presets, missing: [.accessibility, .screenRecording],
                              accessibility: .needed, screenRecording: .needed, microphone: .needed)
        }
        bothThemes("onboarding-1-presets-two-min", size: DS.Size.settingsWindowMin) {
            OnboardingContent(step: .presets, selected: ["basic", "calls"], missing: [.accessibility, .screenRecording, .microphone],
                              accessibility: .needed, screenRecording: .needed, microphone: .needed)
        }
        bothThemes("onboarding-2-permissions", size: DS.Size.settingsWindow) {
            OnboardingContent(step: .permissions, missing: [.accessibility, .screenRecording],
                              accessibility: .granted, screenRecording: .needed, microphone: .needed)
        }

        // Обновление и «Что нового».
        let releases = Array(Changelog.releases.prefix(2))
        let family = releases.first?.version ?? ""
        bothThemes("update-available", size: NSSize(width: 520, height: 640)) {
            WhatsNewContent(state: .available("9.9.9"), currentVersion: family, displayVersion: "9.9.0", releases: releases)
        }
        bothThemes("update-installing", size: NSSize(width: 520, height: 640)) {
            WhatsNewContent(state: .installing("9.9.9"), currentVersion: family, displayVersion: "9.9.0", releases: releases)
        }
        bothThemes("whats-new-list", size: NSSize(width: 520, height: 640)) {
            WhatsNewContent(state: .upToDate, currentVersion: family, displayVersion: "9.9.0", releases: releases)
        }

        // Плавающие панели.
        bothThemes("qr-panel", size: NSSize(width: 340, height: 420)) {
            QRPanelContent(image: Self.demoQR(), text: "https://example.com/demo-link")
        }
        let files = ["Отчёт.pdf", "Схема.png", "Заметки.txt", "Архив.zip"].map { URL(fileURLWithPath: "/demo/\($0)") }
        let shelf = DropShelf.demo(items: files)
        bothThemes("shelf-full", size: NSSize(width: 280, height: 340)) { DropShelfView(shelf: shelf) }
        let empty = DropShelf.demo(items: [])
        bothThemes("shelf-empty", size: NSSize(width: 280, height: 340)) { DropShelfView(shelf: empty) }
        bothThemes("cut-panel", size: NSSize(width: 340, height: 220)) { CutPanelContent(items: files) }
        let groups = [
            CheatGroup(title: "Файл", items: [CheatItem(title: "Новое окно", shortcut: "⌘N"), CheatItem(title: "Открыть…", shortcut: "⌘O"),
                                              CheatItem(title: "Закрыть окно", shortcut: "⌘W")]),
            CheatGroup(title: "Правка", items: [CheatItem(title: "Отменить", shortcut: "⌘Z"), CheatItem(title: "Повторить", shortcut: "⇧⌘Z"),
                                                CheatItem(title: "Найти…", shortcut: "⌘F")]),
            CheatGroup(title: "Mac Utils", items: [CheatItem(title: "Снимок экрана", shortcut: "⌃⌥⌘X"), CheatItem(title: "Полка", shortcut: "⌃⌥D")]),
        ]
        bothThemes("cheatsheet-overlay", size: NSSize(width: 820, height: 340)) {
            CheatSheetContent(appName: "Demo Editor", appIcon: nil, loading: false, groups: groups, sticky: false)
        }
    }

    private static func gradientImage(hue: CGFloat, size: NSSize) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            NSGradient(starting: NSColor(hue: hue.truncatingRemainder(dividingBy: 1), saturation: 0.35, brightness: 0.55, alpha: 1),
                       ending: NSColor(hue: hue.truncatingRemainder(dividingBy: 1), saturation: 0.45, brightness: 0.25, alpha: 1))?
                .draw(in: rect, angle: 160)
            return true
        }
    }

    private static func demoQR() -> NSImage {
        let filter = CIFilter(name: "CIQRCodeGenerator")!
        filter.setValue(Data("https://example.com/demo-link".utf8), forKey: "inputMessage")
        let ci = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: ci)
        let image = NSImage(size: NSSize(width: rep.size.width + 32, height: rep.size.height + 32), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            rep.draw(in: NSRect(x: 16, y: 16, width: rep.size.width, height: rep.size.height))
            return true
        }
        return image
    }

    func testWhatsNew() {
        bothThemes("whats-new", size: NSSize(width: 520, height: 560)) { WhatsNewView() }
    }

    // MARK: Волна 2, исполнитель Е: Toast, статусные HUD, запрос зрителя, ведущий и зритель трансляции
    // Все вью получают готовые значения (без живых моделей), окна не выводятся на экран, личных данных нет.

    /// Рабочий стол из `MacHost.dc.html` / `MacWatch.dc.html`: градиент и условные окна.
    private struct DesktopBackdrop: View {
        var body: some View {
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(red: 0.17, green: 0.19, blue: 0.25), Color(red: 0.09, green: 0.10, blue: 0.13),
                                        Color(red: 0.11, green: 0.16, blue: 0.14)], startPoint: .topLeading, endPoint: .bottomTrailing)
                RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.34, green: 0.38, blue: 0.47)).frame(width: 360, height: 14).offset(x: 50, y: 70)
                RoundedRectangle(cornerRadius: 6).fill(Color(red: 0.26, green: 0.29, blue: 0.38)).frame(width: 460, height: 10).offset(x: 50, y: 98)
                RoundedRectangle(cornerRadius: 16).fill(Color(red: 0.17, green: 0.2, blue: 0.27)).frame(width: 420, height: 250).offset(x: 50, y: 130)
                Circle().fill(Color.dsAcc).frame(width: 14, height: 14)
                    .shadow(color: Color.dsAcc.opacity(0.5), radius: 8).offset(x: 230, y: 220)
            }
        }
    }

    func testToastsAndHUDs() {
        let notes = ["Нет разрешения «Запись экрана»"]
        bothThemes("toast-cards", size: NSSize(width: 560, height: 470)) {
            VStack(alignment: .leading, spacing: 8) {
                ToastCard(text: "Скопировано", symbol: "doc.on.doc.fill", tint: .green, actionTitle: "Показать в Finder", action: {})
                ToastCard(text: "Не удалось начать запись: нет разрешения «Запись экрана»", symbol: "exclamationmark.triangle.fill", tint: .orange)
                ToastCard(text: "Исправляю…", symbol: "sparkles", tint: .purple, actionTitle: "Отмена", action: {})
                ToastCard(text: "Создаю GIF… 42 %", symbol: "photo.stack", tint: .purple)
                ToastCard(text: "Запись отменена", symbol: "xmark.circle.fill", tint: .secondary)
                ToastCard(text: "Ошибка сохранения", symbol: "xmark.octagon.fill", tint: .red)
            }
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color.dsBg)
        }
        bothThemes("share-request-cards", size: NSSize(width: 900, height: 700)) {
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 16) {
                    ShareRequestCard(name: "Марко", viewer: "7312048815", fingerprint: nil,
                                     prompt: .init(kind: .legacy, allowAlways: true, notes: []), moreCount: 0) { _ in }
                    ShareRequestCard(name: "Анна", viewer: "6031184472", fingerprint: "65b6-0673-d6ed-884b",
                                     prompt: .init(kind: .confirmKey, allowAlways: true, notes: []), moreCount: 2) { _ in }
                }
                VStack(spacing: 16) {
                    ShareRequestCard(name: "Олег", viewer: "2187650931", fingerprint: "a1b2-c3d4-e5f6-0718",
                                     prompt: .init(kind: .legacy, allowAlways: false,
                                                   notes: ["ID не подтверждён: этот ID принадлежит другому ключу."]), moreCount: 1) { _ in }
                    ShareRequestCard(name: "", viewer: "", fingerprint: nil,
                                     prompt: .init(kind: .legacy, allowAlways: false, notes: []), moreCount: 0) { _ in }
                }
            }
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color.dsBg)
            .accessibilityLabel(notes.joined())
        }
        bothThemes("hud-recording-meeting-steps", size: NSSize(width: 640, height: 420)) {
            VStack(alignment: .leading, spacing: 12) {
                RecordingHUDContent(elapsed: 83, cancel: {}, stop: {})
                MeetingHUDContent(since: Date().addingTimeInterval(-754), interruption: nil, stalled: false, stop: {})
                MeetingHUDContent(since: Date().addingTimeInterval(-754), interruption: nil, stalled: true, stop: {})
                MeetingHUDContent(since: nil, interruption: "Запись прервана: устройство звука отключено", stalled: false, stop: {})
            }
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color.dsBg)
        }
        bothThemes("hud-share-start", size: NSSize(width: 460, height: 320)) {
            ShareStartCards(items: [.init(id: "4829173056", name: "Саша"), .init(id: "4829173057", name: "Марко, домашний компьютер с длинным именем")]) { _, _ in }
                .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color.dsBg)
        }
        bothThemes("hud-share-bar", size: NSSize(width: 1000, height: 1000)) {
            VStack(alignment: .leading, spacing: 12) {
                ShareBarView(code: "4829173056", viewers: 0) { _ in }
                ShareBarView(code: "4829173056", viewers: 2, names: ["Марко", "Саша"], section: .viewers) { _ in }
                ShareBarView(code: "4829173056", viewers: 2, requests: 1) { _ in }
                ShareBarView(code: "4829173056", viewers: 2, attempt: 3) { _ in }
                ShareBarView(code: "4829173056", viewers: 2, section: .hideHint, hotKey: "⌃⌥B") { _ in }
                ShareBarView(code: "4829173056", viewers: 2, section: .oneWindow) { _ in }
                ShareBarView(code: "4829173056", viewers: 2, section: .sound, demo: true) { _ in }
                ShareDrawingToolbar(annotator: ScreenAnnotator.shared)
            }
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color.dsBg)
        }
    }

    /// Демо-«окно приложения» для коллажа: нарисованные блоки и подписи, никаких снимков экрана.
    private static func demoShot(_ title: String, width: Int, height: Int, hue: CGFloat, unit: CGFloat) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor(white: 0.97, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSColor(hue: hue, saturation: 0.55, brightness: 0.9, alpha: 1).setFill()
        NSRect(x: 0, y: CGFloat(height) - 44 * unit, width: CGFloat(width), height: 44 * unit).fill()
        NSColor(white: 0.88, alpha: 1).setFill()
        for row in 0..<6 {
            NSRect(x: 24 * unit, y: CGFloat(height) - (84 + CGFloat(row) * 30) * unit, width: CGFloat(width) * 0.6, height: 12 * unit).fill()
        }
        NSColor(hue: hue, saturation: 0.7, brightness: 0.75, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: CGFloat(width) - 150 * unit, y: 24 * unit, width: 126 * unit, height: 36 * unit),
                     xRadius: 8 * unit, yRadius: 8 * unit).fill()
        NSAttributedString(string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: 18 * unit), .foregroundColor: NSColor.white])
            .draw(at: NSPoint(x: 18 * unit, y: CGFloat(height) - 33 * unit))
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    private static var demoSteps: [StepShot] {
        // Разные размеры и плотности: третий шаг снят на обычном (не Retina) экране.
        [StepShot(image: demoShot("Демо: открыть меню", width: 960, height: 640, hue: 0.58, unit: 2), unit: 2, rect: nil,
                  caption: "Откройте меню «Файл»"),
         StepShot(image: demoShot("Демо: настройки", width: 720, height: 760, hue: 0.33, unit: 2), unit: 2, rect: nil,
                  caption: "Включите «Автосохранение»"),
         StepShot(image: demoShot("Демо: готово", width: 420, height: 300, hue: 0.08, unit: 1), unit: 1, rect: nil, caption: "")]
    }

    /// ПК в строке меню (MOON-3, доски «Строка меню» и «Уведомления»): вкладка «ПК», блоки настроек, окна о ПК.
    /// Демо: вымышленный ПК и адрес, поддельная проверка порта — ни сети, ни настроек Moonlight этого Mac.
    func testPCStatusDemo() async {
        final class DemoProbe: PCPortProbing, @unchecked Sendable {
            var ms: Int?
            func probe(host: String, port: UInt16, timeout: TimeInterval) async -> Int? { ms }
        }
        final class DemoTailscale: TailscaleReading, @unchecked Sendable {
            func status(address: String) async -> TailscaleStatus.Report? { .init(running: true, selfOnline: true, peerOnline: false) }
        }
        final class Clock: @unchecked Sendable { var now = Date() }
        let prefs: [String: Any] = ["hosts.size": NSNumber(value: 1), "hosts.1.manualaddress": "100.101.102.103",
                                    "hosts.1.customname": "Рабочий ПК", "width": NSNumber(value: 2560), "height": NSNumber(value: 1664),
                                    "fps": NSNumber(value: 60), "bitrate": NSNumber(value: 25_000)]
        let actions = PCStatusActions(connect: { _ in }, openSettings: {})
        func monitor(online: Bool) async -> PCStatusMonitor {
            let probe = DemoProbe(), clock = Clock()
            probe.ms = 18
            let m = PCStatusMonitor(probe: probe, tailscale: DemoTailscale(), network: nil, moonlight: { prefs[$0] }, defaults: suite,
                                    now: { clock.now })
            await m.check()
            m.noteLink(PCLinkSnapshot(online: true, pingMs: 18, uptime: 3 * 3600 + 720, power: "от сети", host: "100.101.102.103"))
            clock.now = clock.now.addingTimeInterval(3 * 3600 + 720)
            if !online {
                m.noteLink(PCLinkSnapshot(online: false, host: "100.101.102.103"))
                probe.ms = nil
                clock.now = clock.now.addingTimeInterval(25 * 60)
                await m.check()
            }
            return m
        }
        let on = await monitor(online: true), off = await monitor(online: false)
        let panel = NSSize(width: DS.Size.popover.width, height: 360)
        bothThemes("pc-status-panel-online", size: panel) {
            VStack(alignment: .leading, spacing: DS.Space.m) { PCStatusPanel(monitor: on, actions: actions) }
                .padding(DS.Space.l).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color.dsPanel)
        }
        bothThemes("pc-status-panel-gone", size: panel) {
            VStack(alignment: .leading, spacing: DS.Space.m) { PCStatusPanel(monitor: off, actions: actions) }
                .padding(DS.Space.l).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color.dsPanel)
        }
        bothThemes("pc-status-settings", size: NSSize(width: 760, height: 560)) {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.m) { PCStatusSettingsView(monitor: on, actions: actions) }
                    .padding(DS.Space.xl)
            }
            .background(Color.dsBg)
        }
        let gone = PCNotice.text(.gone(lastHeard: Date().addingTimeInterval(-1500)), name: "Рабочий ПК", tailscaleKnown: true)
        let sunshine = PCNotice.text(.sunshineDown, name: "Рабочий ПК", tailscaleKnown: true)
        let back = PCNotice.text(.back(away: 3 * 3600 + 23 * 60), name: "Рабочий ПК", tailscaleKnown: true)
        bothThemes("pc-status-notices", size: NSSize(width: 560, height: 250)) {
            VStack(alignment: .leading, spacing: 8) {
                ToastCard(text: gone.title, symbol: gone.symbol, tint: .orange, detail: gone.detail)
                ToastCard(text: sunshine.title, symbol: sunshine.symbol, tint: .orange, detail: sunshine.detail)
                ToastCard(text: back.title, symbol: back.symbol, tint: .green, actionTitle: "Подключить", action: {},
                          detail: back.detail, secondaryTitle: "Позже", secondaryAction: {})
            }
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color.dsBg)
        }
    }

    /// Рабочий стол ПК (MOON-6, доска «Рабочий стол ПК»): плашка стрима и лист настроек. Демо без сети и Moonlight.
    func testPCDesktopDemo() async {
        final class DemoProbe: PCPortProbing, @unchecked Sendable {
            func probe(host: String, port: UInt16, timeout: TimeInterval) async -> Int? { 18 }
        }
        final class DemoTailscale: TailscaleReading, @unchecked Sendable {
            func status(address: String) async -> TailscaleStatus.Report? { nil }
        }
        @MainActor final class NoMoonlight: MoonlightControlling {
            var isRunning = false
            var isInstalled = true
            func activate() {}
            func launch(_ openArguments: [String]) -> Bool { true }
            func quit(_ arguments: [String]) {}
            func terminate() {}
            func streamWindowFrame() -> CGRect? { nil }
            func place(on screen: DesktopScreen, mode: MoonlightPreset.DisplayMode) -> Bool { true }
        }
        let prefs: [String: Any] = ["hosts.size": NSNumber(value: 1), "hosts.1.manualaddress": "100.101.102.103", "hosts.1.customname": "Рабочий ПК"]
        let monitor = PCStatusMonitor(probe: DemoProbe(), tailscale: DemoTailscale(), network: nil, moonlight: { prefs[$0] }, defaults: suite)
        await monitor.check()
        let air = DesktopScreen(id: 1, name: "Встроенный", frame: CGRect(x: 0, y: 0, width: 1280, height: 832), scale: 2, isBuiltin: true)
        let session = DesktopSession(monitor: monitor, moonlight: NoMoonlight(), defaults: suite, screens: { [air] }, cursor: { .zero })
        monitor.presetSource = { session.resolvedPresets() }
        session.open()
        bothThemes("pc-desktop-bar", size: NSSize(width: 640, height: 80)) {
            StreamBar(monitor: monitor, session: session, moveAvailable: true, onMove: {}, onDisconnect: {})
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(white: 0.35))
        }
        bothThemes("pc-desktop-settings", size: NSSize(width: 640, height: 720)) {
            PCDesktopSettingsSheet(session: session, hotKey: "⌃⌥⌘W", done: {})
        }
        bothThemes("pc-desktop-panel", size: NSSize(width: DS.Size.popover.width, height: 360)) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                PCStatusPanel(monitor: monitor, actions: PCStatusActions(connect: { _ in }, openSettings: {}, connectTitle: "Рабочий стол ПК",
                                                                         connectKey: "⌃⌥⌘W"))
            }
            .padding(DS.Space.l).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color.dsPanel)
        }
    }

    /// Файлы на ПК (MOON-4, доска «Файлы на ПК перетаскиванием»): окно прогресса, зона во вкладке «ПК», блок настроек.
    /// Демо: поддельный транспорт, без сети и файлов пользователя.
    func testPCFilesDemo() throws {
        @MainActor final class DemoTransport: PCFileTransport {
            var canSend = true
            var onEvent: (@MainActor (PCFileEvent) -> Void)?
            func send(_ items: [PCFileItem], drag: String?, onEvent: @escaping @MainActor (PCFileEvent) -> Void) -> Bool { self.onEvent = onEvent; return true }
            func cancel() {}
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pc-files-demo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("договор-аренды.pdf"), b = dir.appendingPathComponent("фото-счётчика.heic")
        try Data(count: 9_200_000).write(to: a)
        try Data(count: 9_200_000).write(to: b)
        var now: TimeInterval = 0
        func transfer(_ state: (DemoTransport) -> Void) -> PCFileTransfer {
            let transport = DemoTransport()
            let t = PCFileTransfer(transport: transport, clock: { now })
            t.start([a, b])
            state(transport)
            return t
        }
        now = 0
        let sending = transfer { tr in tr.onEvent?(.progress(bytes: 0, total: 18_400_000, index: 0)); now = 1.6; tr.onEvent?(.progress(bytes: 11_400_000, total: 18_400_000, index: 1)) }
        let waiting = transfer { tr in tr.onEvent?(.progress(bytes: 6_000_000, total: 18_400_000, index: 0)); tr.onEvent?(.waiting) }
        let failed = transfer { tr in tr.onEvent?(.failed("no-space")) }
        bothThemes("pc-files-progress", size: NSSize(width: 520, height: 330)) {
            VStack(spacing: 4) {
                PCFileProgressCard(transfer: sending)
                PCFileProgressCard(transfer: waiting)
                PCFileProgressCard(transfer: failed)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 8).background(Color.dsBg)
        }
        bothThemes("pc-files-dropzone", size: NSSize(width: DS.Size.popover.width, height: 190)) {
            VStack(spacing: DS.Space.m) {
                PCFileDropZone(transfer: sending, available: true)
                PCFileDropZone(transfer: sending, available: false)
            }
            .padding(DS.Space.l).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Color.dsPanel)
        }
        bothThemes("pc-files-settings", size: NSSize(width: 760, height: 200)) {
            VStack(alignment: .leading) { PCFilesSettingsView() }.padding(DS.Space.xl).frame(maxWidth: .infinity, alignment: .topLeading)
                .background(Color.dsBg)
        }
    }

    func testStepsCollageScenes() {
        let steps = Self.demoSteps
        let items = steps.map { StepsPanelItem(id: $0.id, thumbnail: $0.thumbnail) }
        bothThemes("steps-panel", size: NSSize(width: 820, height: 420)) {
            VStack(alignment: .leading, spacing: 12) {
                StepsPanelContent(items: items)
                StepsPanelContent(items: Array(items.prefix(2)), canUndo: true)
                StepsPanelContent(items: items, confirmingCancel: true)
            }
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color.dsBg)
        }
        suite.set(StepsLayout.auto.rawValue, forKey: Pref.screenshotStepsLayout)
        suite.set(true, forKey: Pref.screenshotStepsEqualSize)
        suite.set(true, forKey: Pref.screenshotStepsFrame)
        suite.set(true, forKey: Pref.screenshotStepsTitles)
        suite.set(true, forKey: Pref.screenshotStepsBadges)
        suite.set(true, forKey: Pref.screenshotStepsArrows)
        suite.set(ShotBackground.sky.rawValue, forKey: Pref.screenshotBackground)
        let model = StepsPreviewModel(defaults: suite, steps: { steps })
        bothThemes("steps-preview", size: NSSize(width: 1040, height: 680), settle: 0.5) {
            StepsPreviewView(model: model)
        }
        model.layout = .vertical
        model.windowFrame = false
        bothThemes("steps-preview-vertical", size: NSSize(width: 1040, height: 680), settle: 0.5) {
            StepsPreviewView(model: model)
        }
    }

    func testMacHostAndWatchScenes() {
        // Ведущий: капсула эфира в углу и запрос зрителя снизу (как в MacHost.dc.html).
        bothThemes("mac-host-scene", size: NSSize(width: 1000, height: 620), settle: 0.5) {
            ZStack(alignment: .topTrailing) {
                DesktopBackdrop()
                ShareBarView(code: "4829173056", viewers: 2, requests: 1) { _ in }.padding(20)
                VStack {
                    Spacer()
                    ShareRequestCard(name: "Марко", viewer: "7312048815", fingerprint: nil,
                                     prompt: .init(kind: .legacy, allowAlways: true, notes: []), moreCount: 0) { _ in }
                        .padding(.bottom, 26)
                }
                .frame(maxWidth: .infinity)
            }
        }
        // Зритель: значок эфира, панель инструментов и состояния (как в MacWatch.dc.html).
        bothThemes("mac-watch-scene", size: NSSize(width: 1000, height: 620), settle: 0.5) {
            ZStack(alignment: .bottom) {
                DesktopBackdrop()
                ShareViewerBadge(height: 1080).padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                ShareViewerToolbar(tool: .constant(.draw), color: .constant("green"), playGame: {}).padding(26)
            }
        }
        bothThemes("mac-watch-status", size: NSSize(width: 760, height: 900)) {
            ZStack {
                Color.black
                VStack(spacing: 16) {
                    ViewerStatusCard(.progress("Подключаюсь…"))
                    ViewerStatusCard(.progress("Ждём, пока 603 118 4472 разрешит подключение…"))
                    ViewerStatusCard(.message("Связь прервалась", detail: "Подключаюсь снова, попытка 2 из 7.", busy: true, close: {}))
                    ViewerStatusCard(.message("Связь оборвалась", detail: "Саша: связь пропала и не вернулась за 45 секунд. На экране последний кадр.",
                                              retryTitle: "Подключиться снова", retry: {}, close: {}))
                    ShareStoppedCard(reason: "Связь с сервером прервалась", restart: {}, close: {})
                    ViewerStatusCard(.ended("Трансляция завершена", warning: "Ключ этого компьютера изменился.",
                                            accept: {}, dismiss: {}))
                }
            }
        }
    }
}

/// Условный экран с выделением, плашкой размера и панелью инструментов (как `Capture.dc.html`): рисуется кодом приложения.
private struct CapturePreview: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { CapturePreviewView() }
    func updateNSView(_ view: NSView, context: Context) {}
}

private final class CapturePreviewView: NSView {
    private let toolbar = CaptureToolbar()

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(toolbar)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        toolbar.setFrameOrigin(NSPoint(x: 40, y: 40))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGradient(colors: [NSColor(srgbRed: 0.17, green: 0.19, blue: 0.25, alpha: 1), NSColor(srgbRed: 0.09, green: 0.10, blue: 0.13, alpha: 1)])?
            .draw(in: bounds, angle: -45)
        let selection = NSRect(x: 60, y: 180, width: 560, height: 330)
        NSColor(srgbRed: 0.22, green: 0.26, blue: 0.34, alpha: 1).setFill()
        selection.fill()
        let dim = NSBezierPath(rect: bounds)
        dim.append(NSBezierPath(rect: selection))
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.45).setFill()
        dim.fill()
        let border = NSBezierPath(roundedRect: selection.insetBy(dx: -1, dy: -1), xRadius: 2, yRadius: 2)
        border.lineWidth = 2
        DS.Palette.acc.setStroke()
        border.stroke()
        for corner in [NSPoint(x: selection.minX, y: selection.minY), NSPoint(x: selection.maxX, y: selection.minY),
                       NSPoint(x: selection.minX, y: selection.maxY), NSPoint(x: selection.maxX, y: selection.maxY)] {
            let square = NSBezierPath(roundedRect: NSRect(x: corner.x - 4.5, y: corner.y - 4.5, width: 9, height: 9), xRadius: 3, yRadius: 3)
            DS.Palette.acc.setFill()
            square.fill()
        }
        CaptureView.drawSizeBadge(width: 1120, height: 660, selection: selection, canvas: bounds)
    }
}

/// Буфер в памяти для снимков: настоящий буфер Mac не трогается.
@MainActor
final class SnapshotPasteboard: PCPasteboard {
    var changeCount = 0
    var types: [String] = []
    func readText() -> String? { nil }
    func readImagePNG() -> (png: Data, width: Int, height: Int)? { nil }
    func write(text: String) -> Int { changeCount += 1; return changeCount }
    func write(png: Data) -> Int? { changeCount += 1; return changeCount }
}
