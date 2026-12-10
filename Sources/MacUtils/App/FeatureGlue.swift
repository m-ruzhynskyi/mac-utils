import AppKit
import MUCore
import MUDesign
import MUFeatureCatalog
import MUGaze
import MUHiddenScreen
import MUScreenShare
import MUWellbeing
import MUWinter

/// Каталог «Функции» в приложении: умолчания, перенос настроек, сочетания и остановка выключенного.
/// Модули функций о каталоге не знают: выключенная функция останавливается через свои же ключи (`FeatureCatalog.setOn`)
/// или, если её состояние не в настройках (скрытый экран, подсказчик, зима, взгляд, связь с ПК), — отсюда.
@MainActor
enum FeatureGlue {
    /// Умолчания своих ключей регистрируются сразу, при первом обращении (и в тестах, где `prepare` не зовут).
    nonisolated static let catalog: FeatureCatalog = {
        let catalog = FeatureCatalog(features: FeatureList.all)
        catalog.registerDefaults()
        return catalog
    }()
    static let model = FeatureCatalogModel(catalog: catalog)

    /// В начале запуска, сразу после `Pref.register()` и до запуска функций.
    static func prepare(defaults: UserDefaults = .standard) {
        FirstRun.skipOnboardingOnUpdate(defaults: defaults, existingInstall: existingInstall(defaults),
                                        catalogMigrated: defaults.bool(forKey: FeatureCatalog.migratedKey))
        catalog.migrateIfNeeded(existingInstall: existingInstall(defaults), persistedKeys: persistedKeys(defaults),
                                legacyDefaults: FeatureList.legacyDefaults, freshPreset: FeatureList.recommendedFeatures)
        model.refresh()
        HotKeyCenter.shared.isAllowed = { catalog.allowsHotKey($0) }
        model.onChange.append { off, on in changed(off: off, on: on) }
    }

    /// Mac Utils уже стоял на этом Mac (приветствие показывали или «Что нового» уже видели).
    static func existingInstall(_ defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: Pref.didShowWelcome) || defaults.object(forKey: Pref.lastSeenChangelog) != nil
    }

    /// Ключи, записанные на диск (без умолчаний `register`).
    static func persistedKeys(_ defaults: UserDefaults) -> Set<String> {
        guard let id = Bundle.main.bundleIdentifier, let domain = defaults.persistentDomain(forName: id) else { return [] }
        return Set(domain.keys)
    }

    static func isOn(_ id: String) -> Bool { model.isOn(id) }

    // MARK: Включение и разрешения по запросу

    /// Выдано ли разрешение (тесты подменяют: настоящие проверки читают состояние TCC).
    static var isGranted: (FeaturePermission) -> Bool = PermissionAccess.isGranted
    /// Попросить разрешения у macOS (тесты подменяют: настоящий запрос показывает системное окно).
    static var requestPermissions: ([FeaturePermission]) -> Void = PermissionAccess.request

    /// Разрешения функции, которых ещё нет и которые можно попросить сразу. Полный доступ к диску и автоматизацию
    /// macOS спрашивает сама при первом использовании — их в списке нет (в карточке они подписаны).
    static func missingPermissions(_ id: String) -> [FeaturePermission] {
        catalog.permissions(of: [id] + (catalog.feature(id)?.requires ?? []))
            .filter { PermissionAccess.askable.contains($0) && !isGranted($0) }
    }

    /// Включить функцию по просьбе человека (каталог, поиск, «Включить и выполнить») и сразу попросить недостающие
    /// разрешения — только её, а не «все три» на первом запуске.
    static func enable(_ id: String) {
        let missing = missingPermissions(id)
        model.setOn(id, true)
        if !missing.isEmpty { requestPermissions(missing) }
    }

    /// «Открыть с помощью» / файл на значок: нужный плеер или редактор включается без вопросов; плашка говорит, где выключить.
    /// Возвращает включённые (`id`).
    @discardableResult
    static func enableForOpenedFiles(player: Bool, editor: Bool, notify: ((String) -> Void)? = nil) -> [String] {
        let turnedOn = [(player, "videoPlayer"), (editor, "textEditor")].filter { $0.0 && enableQuietly($0.1) }.map(\.1)
        let notify = notify ?? { Toast.show("Функция «\($0)» включена", detail: "Выключить можно в Параметрах → «Функции»", duration: 4) }
        for id in turnedOn { if let title = catalog.feature(id)?.title { notify(title) } }
        return turnedOn
    }

    /// Включить без вопросов (явная просьба человека, разрешения не нужны): «Открыть с помощью» → редактор, плеер.
    /// Возвращает `true`, если функция была выключена.
    @discardableResult
    /// Включили из поиска (боковая панель, палитра ⌃⌥⌘K): включить и плашка — где теперь функция, с «Отменить».
    static func enableFromSearch(_ id: String) {
        guard let feature = catalog.feature(id) else { return }
        enable(id)
        let where_ = StatusMenu.featuresInMenu.contains(id) ? "в меню 🔧 → «\(feature.category.title)», поиске и сочетаниях"
                                                            : "в боковой панели, поиске и сочетаниях"
        Toast.show("Функция «\(feature.title)» включена",
                   action: Toast.Action(title: "Отменить") { model.setOn(id, false) },
                   detail: "Теперь она \(where_)")
    }

    static func enableQuietly(_ id: String) -> Bool {
        guard !isOn(id) else { return false }
        model.setOn(id, true)
        return true
    }
    nonisolated static func isVisible(_ section: SettingsSection) -> Bool { catalog.isVisible(section) }

    /// Связь с ПК (MU Link и всё, что на ней) — только когда функция включена.
    private static var pcStarted = false
    /// У этих частей нет остановки: они только подписываются на связь, повторно их не запускаем.
    private static var pcGluesStarted = false

    static func startPCIfEnabled() {
        guard isOn("pc"), !pcStarted else { return }
        pcStarted = true
        LinkCenter.start()
        PCStatusCenter.start(); PCDesktopCenter.start(); PCFilesCenter.start(); PCRemoteCenter.start()
        if !pcGluesStarted { pcGluesStarted = true; PCPowerGlue.start(); PCClipboardGlue.start(); PCLinksGlue.start() }
    }

    private static func stopPC() {
        guard pcStarted else { return }
        pcStarted = false
        PCRemoteCenter.stop()
        PCDesktopCenter.stop()
        PCFilesCenter.stop()
        PCStatusCenter.stop()
        LinkCenter.stop()
    }

    /// Что было включено внутри функции, когда её выключили в каталоге: вернётся при включении (`id`).
    static let resumeKey = "featureCatalog.resume"

    private static func changed(off: Set<String>, on: Set<String>, defaults: UserDefaults = .standard) {
        HotKeyCenter.shared.refreshAllowed()
        var resume = Set(defaults.stringArray(forKey: resumeKey) ?? [])
        if off.contains("hiddenScreen"), HiddenScreenUI.controller.state.isEnabled { HiddenScreenUI.controller.setEnabled(false) }
        if off.contains("copilot"), CopilotGlue.shared.session.isOn { CopilotGlue.shared.toggle() }
        if off.contains("winter"), WinterController.shared.settings.enabled {
            resume.insert("winter")
            WinterController.shared.setEnabled(false)
        }
        if on.contains("winter"), resume.remove("winter") != nil { WinterController.shared.setEnabled(true) }
        defaults.set(resume.isEmpty ? nil : resume.sorted(), forKey: resumeKey)
        if off.contains("wellbeing"), KeepAwake.shared.isActive { KeepAwake.shared.stop() }
        if off.contains("share"), ScreenShare.shared.state != .idle { ScreenShare.shared.stop() }
        if off.contains("gaze"), GazeService.shared.isOn { GazeService.shared.setOn(false) }
        if off.contains("pc") { stopPC() }
        if on.contains("pc") { startPCIfEnabled() }
        AppStatusItem.shared.sync()
    }
}

/// Разрешения macOS для каталога: проверка и запрос (системные окна — только по кнопке человека).
@MainActor
enum PermissionAccess {
    /// Те, что можно попросить сразу при включении функции.
    static let askable: Set<FeaturePermission> = [.accessibility, .screenRecording, .microphone, .camera]

    static func isGranted(_ permission: FeaturePermission) -> Bool {
        switch permission {
        case .accessibility: return Permissions.accessibility
        case .screenRecording: return Permissions.screenRecording
        case .microphone: return Permissions.microphone == .granted
        case .camera: return Permissions.camera == .granted
        case .fullDiskAccess, .automation: return true
        }
    }

    /// Как кнопки на странице «Общие»: запрос, а для универсального доступа и записи экрана — ещё и нужная панель
    /// «Системных настроек» (одна, первая недостающая).
    static func request(_ permissions: [FeaturePermission]) {
        for permission in permissions {
            switch permission {
            case .accessibility: Permissions.requestAccessibility()
            case .screenRecording: Permissions.requestScreenRecording()
            // Уже запрещено — macOS второй раз не спросит: открыть панель, как кнопка на странице «Общие».
            case .microphone:
                if Permissions.microphone == .notAsked { Permissions.requestMicrophone() } else { Permissions.open(.microphone) }
            case .camera:
                if Permissions.camera == .notAsked { Permissions.requestCamera { _ in } } else { Permissions.open(.camera) }
            case .fullDiskAccess, .automation: break
            }
        }
        if permissions.contains(.accessibility) { Permissions.open(.accessibility) }
        else if permissions.contains(.screenRecording) { Permissions.open(.screenRecording) }
    }
}
