import AppKit
import MUCore
import MUDesign
import MUFeatureCatalog
import MUGaze
import MUHiddenScreen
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
        catalog.migrateIfNeeded(existingInstall: existingInstall(defaults), persistedKeys: persistedKeys(defaults))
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
    nonisolated static func isVisible(_ section: SettingsSection) -> Bool { catalog.isVisible(section) }

    /// Связь с ПК (MU Link и всё, что на ней) — только когда функция включена.
    private static var pcStarted = false
    /// У этих частей нет остановки: они только подписываются на связь, повторно их не запускаем.
    private static var pcGluesStarted = false

    static func startPCIfEnabled() {
        guard isOn("pc"), !pcStarted else { return }
        pcStarted = true
        LinkCenter.start()
        PCStatusCenter.start(); PCDesktopCenter.start(); PCFilesCenter.start()
        if !pcGluesStarted { pcGluesStarted = true; PCPowerGlue.start(); PCClipboardGlue.start(); PCLinksGlue.start() }
    }

    private static func stopPC() {
        guard pcStarted else { return }
        pcStarted = false
        PCDesktopCenter.stop()
        PCFilesCenter.stop()
        PCStatusCenter.stop()
        LinkCenter.stop()
    }

    private static func changed(off: Set<String>, on: Set<String>) {
        HotKeyCenter.shared.refreshAllowed()
        if off.contains("hiddenScreen"), HiddenScreenUI.controller.state.isEnabled { HiddenScreenUI.controller.setEnabled(false) }
        if off.contains("copilot"), CopilotGlue.shared.session.isOn { CopilotGlue.shared.toggle() }
        if off.contains("winter"), WinterController.shared.settings.enabled { WinterController.shared.setEnabled(false) }
        if off.contains("gaze"), GazeService.shared.isOn { GazeService.shared.setOn(false) }
        if off.contains("pc") { stopPC() }
        if on.contains("pc") { startPCIfEnabled() }
        AppStatusItem.shared.sync()
    }
}
