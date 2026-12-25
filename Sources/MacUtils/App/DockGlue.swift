import AppKit
import MUAppSwitcher
import MUCore
import MUDesign
import MUDock
import MUHiddenScreen
import MUMoonlightKeys
import MUScreenShare
import MUWindowSnap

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
        ownWindows: { ownWindows(NSApp.windows) },
        isLive: { ScreenShare.shared.isLive },
        hideFromViewers: { AppRouter.shared.hideFromViewers($0) },
        clamp: { point, edge, displays, neighbours in
            DockEdge(rawValue: edge.rawValue).flatMap { DockEdgeGuard.clamp(point, edge: $0, displays: displays, neighbours: neighbours) }
        })

    /// Место для окон, которые мини-окно убирает с экрана: угол экрана, видна полоска в 1 pt; запасное — виртуальный дисплей.
    static func parking(_ place: WindowParking = .shared) -> DockParking {
        var parking = DockParking()
        parking.homes = { place.homes }
        parking.isHeld = { place.isHeld($0) }
        parking.isDisplay = VirtualDisplay.isParking
        parking.unpark = { place.unpark($0) }
        parking.park = { id, pid in
            switch await place.park(id, pid: pid) {
            case nil: return nil
            case .noAccess: return .noAccess
            case .notHere: return .notHere
            case .notMoved: return .failed
            }
        }
        return parking
    }

    /// Свои обычные окна по тем же правилам, что у переключателя: панели и оверлеи не попадают.
    static func ownWindows(_ windows: [NSWindow]) -> [DockOwnWindow] {
        let height = CGDisplayBounds(CGMainDisplayID()).height
        return windows.filter { WindowList.isSwitchable($0) && $0.windowNumber > 0 && ($0.isVisible || $0.isMiniaturized && $0.isOnActiveSpace) }.map {
            let frame = $0.frame
            return DockOwnWindow(id: CGWindowID($0.windowNumber), title: $0.title,
                                 frame: CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height),
                                 isMinimized: $0.isMiniaturized)
        }
    }

    /// Из `syncFeatures` при каждом изменении настроек: дёшево, пока Dock выключен.
    func sync() {
        connect()
        let isOn = UserDefaults.standard.bool(forKey: Pref.dock)
        if !isOn, !recovered { DockController.shared.recoverSystemDock() }
        // Mac Utils упала, пока окна были убраны: возвращаем, даже если Dock теперь выключен.
        if !recovered { WindowParking.shared.recover() }
        recovered = true
        DockController.shared.sync(isOn: isOn)
        syncHotKey(isOn: isOn)
    }

    /// Сочетания заняты, только пока Dock включён.
    func syncHotKey(isOn: Bool, center: HotKeyCenter = .shared) {
        guard isOn else {
            center.unregister(id: HotKeyID.dockMiniWindow)
            center.unregister(id: HotKeyID.dockWatchArea)
            center.unregister(id: HotKeyID.dockRemoveArea)
            return
        }
        let tile = HotKeyAction.dockMiniWindow.defaultCombo, area = HotKeyAction.dockWatchArea.defaultCombo, remove = HotKeyAction.dockRemoveArea.defaultCombo
        center.register(id: HotKeyID.dockMiniWindow, keyCode: tile.keyCode, modifiers: tile.modifiers) { AppAction(hotKey: .dockMiniWindow).run() }
        center.register(id: HotKeyID.dockWatchArea, keyCode: area.keyCode, modifiers: area.modifiers) { AppAction(hotKey: .dockWatchArea).run() }
        center.register(id: HotKeyID.dockRemoveArea, keyCode: remove.keyCode, modifiers: remove.modifiers) { AppAction(hotKey: .dockRemoveArea).run() }
    }

    /// Окно, с которым работает человек. Без «Универсального доступа» — первое окно передней программы.
    static func focusedWindow() -> DockWidgetsCenter.Focused {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return .none }
        guard pid != ProcessInfo.processInfo.processIdentifier else { return .own }
        let id = WindowTiler.focusedWindow(of: pid).flatMap(AXWindowID.of) ?? CGWindowEntry.onScreen().first { $0.pid == pid }?.id
        return id.map { .window($0, pid) } ?? .none
    }

    func shutdown() {
        DockController.shared.stop()
        WindowParking.shared.shutdown()
    }

    private func connect() {
        guard !connected else { return }
        connected = true
        let dock = DockController.shared
        dock.environment = Self.environment
        dock.parking = Self.parking()
        DockWidgetsCenter.shared.parking = dock.parking
        WindowParking.shared.onChange = {
            DockWidgetsCenter.shared.parkingChanged()
            if ScreenShare.shared.isLive { ScreenShare.shared.refreshVideoFilter() }
        }
        DockWidgetsCenter.shared.areaShortcut = { HotKeyRegistry.combo(for: .dockWatchArea).title }
        DockWidgetsCenter.shared.removeAreaShortcut = { HotKeyRegistry.combo(for: .dockRemoveArea).title }
        dock.openSettings = { SettingsWindowController.shared.show(section: .dock) }
        DockWidgetsGlue.shared.connect()
        // Зрителям панель видна, только если человек разрешил; окна, которые уже скрывают другие («Зима»), остаются скрытыми.
        AppRouter.shared.hideFromShare { DockController.shared.windowNumbers }
        // И полоску убранного окна у края экрана.
        AppRouter.shared.hideFromShare { Set(WindowParking.shared.homes.keys.map(Int.init)) }
        dock.onWindowsChange = { if ScreenShare.shared.isLive { ScreenShare.shared.refreshVideoFilter() } }
    }
}
