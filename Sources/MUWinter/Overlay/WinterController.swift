import AppKit
import Combine
import MUCore
import QuartzCore

/// Что «Зиме» нужно знать от приложения (без зависимости от других функций).
@MainActor
package protocol WinterEnvironment: AnyObject {
    /// Идёт наша трансляция экрана.
    var isBroadcasting: Bool { get }
    /// Экран, на котором зимы не бывает (виртуальный дисплей «Скрытого экрана»).
    func isExcludedDisplay(_ id: CGDirectDisplayID) -> Bool
}

@MainActor
private final class NoEnvironment: WinterEnvironment {
    var isBroadcasting: Bool { false }
    func isExcludedDisplay(_ id: CGDirectDisplayID) -> Bool { false }
}

/// Оверлей одного экрана: панель, слои, сцена и свой CADisplayLink.
@MainActor
private final class ScreenOverlay: NSObject {
    let key: String
    var displayID: CGDirectDisplayID
    let panel: WinterOverlayPanel
    let host: NSView
    let renderer: WinterLayerRenderer
    var scene: WinterScene
    var link: CADisplayLink?
    var lastTimestamp: CFTimeInterval = 0
    var flakeCount = 0
    var hiddenForFullscreen = false
    weak var owner: WinterController?

    init(key: String, displayID: CGDirectDisplayID, nsFrame: NSRect, geometry: WinterScreenGeometry, scale: Double, dark: Bool,
         showInCapture: Bool, seed: Int) {
        self.key = key
        self.displayID = displayID
        panel = WinterOverlayPanel(frame: nsFrame, showInCapture: showInCapture)
        host = NSView(frame: NSRect(origin: .zero, size: nsFrame.size))
        host.wantsLayer = true
        renderer = WinterLayerRenderer(dark: dark, scale: scale)
        scene = WinterScene(geometry: geometry, seed: seed)
        super.init()
        host.layer?.addSublayer(renderer.root)
        renderer.root.frame = host.bounds
        panel.contentView = host
    }

    func startLink(fps: Int) {
        if link == nil {
            let l = host.displayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
            lastTimestamp = 0
        }
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: Float(min(fps, 30)), maximum: Float(fps), preferred: Float(fps))
    }

    func stopLink() {
        link?.invalidate()
        link = nil
    }

    @objc func tick(_ link: CADisplayLink) {
        let dt = lastTimestamp == 0 ? 0 : min(0.05, max(0, link.timestamp - lastTimestamp))
        lastTimestamp = link.timestamp
        owner?.frame(self, dt: dt)
    }
}

/// «Зима» целиком: настройки, состояние, оверлеи по экранам, опрос окон. Выключена — ни окон, ни таймеров, ни наблюдателей.
@MainActor
package final class WinterController: ObservableObject {
    package static let shared = WinterController()

    @Published package private(set) var settings: WinterSettings
    @Published package private(set) var state: WinterRunState = .off

    package var environment: WinterEnvironment = NoEnvironment()
    package var windowSource: WinterWindowSource = CGWindowSource()
    package var dockSource: WinterDockSource = AXDockSource()
    /// Изменилось состояние (для меню и трансляции).
    package var onChange: [() -> Void] = []

    private let store: WinterSettingsStore
    private let sceneStore: WinterSceneStore
    private var overlays: [String: ScreenOverlay] = [:]
    private var saved: WinterSavedScene
    private var pollTimer: Timer?
    private var slowTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var appearanceObservation: NSKeyValueObservation?
    private var screenLocked = false
    private var screensAsleep = false
    private let start = CACurrentMediaTime()
    private var conditions = WinterConditions()
    private var lastSave = Date()

    package init(store: WinterSettingsStore = WinterSettingsStore(), sceneStore: WinterSceneStore = WinterSceneStore(url: WinterSceneStore.defaultURL)) {
        self.store = store
        self.sceneStore = sceneStore
        settings = store.load()
        saved = sceneStore.load()
    }

    // MARK: Управление

    package func update(_ change: (inout WinterSettings) -> Void) {
        var s = settings
        change(&s)
        s = s.normalized()
        guard s != settings else { return }
        settings = s
        store.save(s)
        sync()
    }

    package func setEnabled(_ on: Bool) { update { $0.enabled = on; if on { $0.paused = false } } }
    package func togglePause() { update { $0.paused.toggle() } }
    package func apply(_ preset: WinterAtmosphere) { update { preset.apply(to: &$0) } }

    /// «Расчистить снег»: анимированно убирает лежащий снег на всех экранах.
    package func clearSnow() {
        let t = now
        for o in overlays.values {
            o.scene.clearSnow(time: t)
            if !state.isRunning { o.renderer.render(scene: o.scene, garland: garland(for: o), time: t, gust: 0, calm: true, drawSnow: false) }
        }
        if !state.isRunning {
            // На паузе расчистка всё равно доигрывается: кадры только на её время.
            for o in overlays.values where !o.hiddenForFullscreen { o.startLink(fps: 30) }
            DispatchQueue.main.asyncAfter(deadline: .now() + WinterConstants.clearSeconds + 0.2) { [weak self] in self?.sync() }
        }
    }

    /// «Сбросить сцену»: забыть лежащий снег (и файл сцены).
    package func resetScene() {
        sceneStore.remove()
        saved = WinterSavedScene()
        let keys = Array(overlays.keys)
        for k in keys { teardown(k) }
        sync()
    }

    /// Номера окон «Зимы» (трансляция их скрывает, пока зима не должна быть видна в захвате).
    package var windowNumbers: Set<Int> { Set(overlays.values.map { $0.panel.windowNumber }.filter { $0 > 0 }) }

    /// Окна «Зимы», которые надо прятать из нашей трансляции.
    package var shareHiddenWindowNumbers: Set<Int> { settings.showInCapture ? [] : windowNumbers }

    package var isOn: Bool { state != .off }

    // MARK: Состояние

    /// Привести всё в соответствие с настройками и обстоятельствами. Дёшево, можно звать часто.
    package func sync() {
        refreshConditions()
        let newState = WinterPolicy.state(settings: settings, conditions: conditions)
        let changed = newState != state
        if changed { state = newState }
        if newState == .off {
            stopEverything()
        } else {
            startObservers()
            // Скрытую от захвата панель macOS не делает снова видимой — такие панели пересоздаются (сцена сохраняется).
            for (k, o) in overlays where o.panel.isCaptureVisible != settings.showInCapture { teardown(k) }
            rebuildScreens()
            applyState()
        }
        if changed { onChange.forEach { $0() } }
    }

    private func applyState() {
        let calm = { if case let .running(_, c) = state { return c } else { return false } }()
        let targets = overlays.values.map { SnowField.target(width: $0.scene.size.width, height: $0.scene.size.height, settings: settings) }
        let budget = SnowField.budget(targets: targets)
        for (o, n) in zip(overlays.values, budget) {
            o.flakeCount = n
        }
        AppRouter.shared.refreshRecordingFilter()
        switch state {
        case let .running(perf, _):
            for o in overlays.values where !o.hiddenForFullscreen { o.startLink(fps: perf.frameRate) }
            schedulePoll(after: 0)
        case .paused:
            pollTimer?.invalidate()
            pollTimer = nil
            for o in overlays.values {
                o.stopLink()
                o.scene.step(dt: 0, time: now, settings: settings, running: false, calm: calm, flakeCount: 0)
                o.renderer.render(scene: o.scene, garland: garland(for: o), time: now, gust: 0, calm: true, drawSnow: false)
            }
            saveScene()
        case .off:
            break
        }
        if slowTimer == nil {
            slowTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.slowTick() } }
        }
    }

    private func slowTick() {
        let before = conditions
        refreshConditions()
        if before != conditions { sync() }
        if Date().timeIntervalSince(lastSave) > 30, state.isRunning { saveScene() }
    }

    private func refreshConditions() {
        conditions = WinterConditions(
            onBattery: settings.enabled ? WinterPower.onBattery : false,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            screenLocked: screenLocked || screensAsleep,
            frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            broadcasting: environment.isBroadcasting)
    }

    private var now: Double { CACurrentMediaTime() - start }

    private var isDark: Bool { NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    // MARK: Экраны

    package static func key(for id: CGDirectDisplayID) -> String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return "display-\(id)" }
        return CFUUIDCreateString(nil, uuid) as String
    }

    /// Экраны, на которых должна быть зима: не выключенные в настройках и не виртуальный дисплей «Скрытого экрана».
    private func wantedScreens() -> [(String, NSScreen, CGDirectDisplayID)] {
        NSScreen.screens.compactMap { s in
            guard let id = s.displayID, !environment.isExcludedDisplay(id) else { return nil }
            let key = Self.key(for: id)
            return settings.disabledDisplays.contains(key) ? nil : (key, s, id)
        }
    }

    private func geometry(of screen: NSScreen, key: String) -> WinterScreenGeometry {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let f = screen.frame
        let cg = CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height)
        let menu = max(0, f.maxY - screen.visibleFrame.maxY)
        return WinterScreenGeometry(key: key, frame: cg, menuBarHeight: menu)
    }

    private func rebuildScreens() {
        let wanted = wantedScreens()
        let keys = Set(wanted.map(\.0))
        for k in overlays.keys where !keys.contains(k) { teardown(k) }
        let dark = isDark
        for (i, (key, screen, id)) in wanted.enumerated() {
            let geo = geometry(of: screen, key: key)
            let scale = Double(screen.backingScaleFactor)
            if let o = overlays[key] {
                o.displayID = id
                if o.panel.frame != screen.frame { o.panel.setFrame(screen.frame, display: false) }
                o.host.frame = NSRect(origin: .zero, size: screen.frame.size)
                o.renderer.root.frame = o.host.bounds
                o.scene.setGeometry(geo)
                o.renderer.setAppearance(dark: dark, scale: scale)
                o.renderer.root.contentsScale = scale
                continue
            }
            let o = ScreenOverlay(key: key, displayID: id, nsFrame: screen.frame, geometry: geo, scale: scale, dark: dark,
                                  showInCapture: settings.showInCapture, seed: 5 + i * 4)
            o.owner = self
            if let s = saved.screens[key] { o.scene.restore(s) }
            overlays[key] = o
            o.panel.orderFrontRegardless()
            pollNow()
        }
    }

    private func teardown(_ key: String) {
        guard let o = overlays.removeValue(forKey: key) else { return }
        saved.screens[key] = o.scene.saved
        o.stopLink()
        o.panel.orderOut(nil)
        o.panel.close()
    }

    private func stopEverything() {
        saveScene()
        for k in Array(overlays.keys) { teardown(k) }
        pollTimer?.invalidate(); pollTimer = nil
        slowTimer?.invalidate(); slowTimer = nil
        for o in observers { NotificationCenter.default.removeObserver(o); NSWorkspace.shared.notificationCenter.removeObserver(o) }
        for o in distributedObservers { DistributedNotificationCenter.default().removeObserver(o) }
        observers.removeAll()
        distributedObservers.removeAll()
        appearanceObservation = nil
        AppRouter.shared.refreshRecordingFilter()
    }

    /// Выход из приложения: сохранить сцену и убрать окна.
    package func shutdown() { stopEverything() }

    // MARK: Опрос окон

    private func schedulePoll(after interval: Double) {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: max(0.001, interval), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollNow() }
        }
    }

    private func pollNow() {
        guard state != .off, !overlays.isEmpty else { return }
        let windows = windowSource.windows()
        let dock = dockSource.dock()
        let rules = WinterSurfaceRules(ownPID: ProcessInfo.processInfo.processIdentifier, noDriftApps: Set(settings.noDriftApps),
                                       showInCapture: settings.showInCapture)
        let own = windowNumbers
        let t = now
        var interval = 1 / WinterConstants.idlePollHz
        for o in overlays.values {
            o.scene.updateSurfaces(windows: windows, dock: dock, settings: settings, rules: rules, ownWindowIDs: own, now: t)
            o.scene.applyPendingRestore()
            interval = min(interval, o.scene.pollInterval(now: t))
            let hide = o.scene.fullscreenHere && !settings.overFullscreen
            if hide != o.hiddenForFullscreen {
                o.hiddenForFullscreen = hide
                if hide { o.stopLink(); o.panel.orderOut(nil) } else { o.panel.orderFrontRegardless() }
            }
            if case let .running(perf, _) = state, !hide { o.startLink(fps: perf.frameRate) }
            if !state.isRunning {
                o.renderer.render(scene: o.scene, garland: garland(for: o), time: t, gust: 0, calm: true, drawSnow: false)
            }
        }
        if state.isRunning { schedulePoll(after: interval) }
    }

    // MARK: Кадр

    fileprivate func frame(_ o: ScreenOverlay, dt: Double) {
        let t = now
        let running = state.isRunning
        let calm = { if case let .running(_, c) = state { return c } else { return true } }()
        o.scene.step(dt: dt, time: t, settings: settings, running: running, calm: calm, flakeCount: o.flakeCount)
        let wind = WinterWindState.at(time: t, settings: settings, calm: calm)
        o.renderer.render(scene: o.scene, garland: garland(for: o, calm: calm), time: t, gust: wind.gust, calm: calm,
                          drawSnow: running && settings.snowOn)
    }

    private func garland(for o: ScreenOverlay, calm: Bool = true) -> Garland? {
        guard settings.garlandOn else { return nil }
        return Garland(width: o.scene.size.width, y0: o.scene.geometry.menuBarHeight, settings: settings, calm: calm)
    }

    // MARK: Сохранение

    private func saveScene() {
        for o in overlays.values { saved.screens[o.key] = o.scene.saved }
        sceneStore.save(saved)
        lastSave = Date()
    }

    // MARK: Наблюдатели (только пока зима включена)

    private func startObservers() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default, ws = NSWorkspace.shared.notificationCenter
        let resync: (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.sync() } }
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: resync))
        observers.append(nc.addObserver(forName: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: .main, using: resync))
        observers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main, using: resync))
        observers.append(ws.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main, using: resync))
        observers.append(ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollNow() }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.screensAsleep = true; self.sync() }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.screensAsleep = false; self.sync() }
        })
        let dnc = DistributedNotificationCenter.default()
        distributedObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.screenLocked = true; self.sync() }
        })
        distributedObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.screenLocked = false; self.sync() }
        })
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.sync() } }
        }
    }
}
