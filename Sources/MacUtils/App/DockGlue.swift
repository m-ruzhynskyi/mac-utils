import AppKit
import MUCore
import MUDesign
import MUDock
import MUHiddenScreen
import MUMoonlightKeys
import MUScreenShare

/// Связка своего Dock с приложением: главный выключатель, «Скрытый экран», стримы и трансляция.
@MainActor
final class DockGlue {
    static let shared = DockGlue()
    private var connected = false
    /// Запись о системном Dock после падения разбирается один раз за запуск.
    private var recovered = false

    static let environment = DockEnvironment(
        isHiddenDisplay: { CGDisplayVendorNumber($0) == HiddenDisplay.vendorID },
        isChosenHidden: { id in
            guard let id else { return nil }
            return HiddenScreenOptions.apps(fromBundleIDs: UserDefaults.standard.stringArray(forKey: Pref.hiddenScreenApps))
                .contains { $0.matches(bundleID: id) }
        },
        // Стрим другого ПК (Moonlight, MU Stream): искусственных нажатий не шлём, на весь экран край ему не занимаем.
        isStream: { $0.map(StreamApps.all.contains) ?? false },
        isAway: { HiddenScreenUI.controller.state.isEnabled && DockAway.isEnabled },
        isLive: { ScreenShare.shared.isLive },
        hideFromViewers: { AppRouter.shared.hideFromViewers($0) },
        clamp: { point, edge, displays, neighbours in
            DockEdge(rawValue: edge.rawValue).flatMap { DockEdgeGuard.clamp(point, edge: $0, displays: displays, neighbours: neighbours) }
        })

    /// Из `syncFeatures` при каждом изменении настроек: дёшево, пока Dock выключен.
    func sync() {
        connect()
        let isOn = UserDefaults.standard.bool(forKey: Pref.dock)
        if !isOn, !recovered { DockController.shared.recoverSystemDock() }
        recovered = true
        DockController.shared.sync(isOn: isOn)
    }

    func shutdown() { DockController.shared.stop() }

    private func connect() {
        guard !connected else { return }
        connected = true
        let dock = DockController.shared
        dock.environment = Self.environment
        dock.openSettings = { SettingsWindowController.shared.show(section: .dock) }
        // Зрителям панель не показываем; окна, которые уже скрывают другие («Зима»), остаются скрытыми.
        AppRouter.shared.hideFromShare { DockController.shared.windowNumbers }
        dock.onWindowsChange = { if ScreenShare.shared.isLive { ScreenShare.shared.refreshVideoFilter() } }
    }
}
