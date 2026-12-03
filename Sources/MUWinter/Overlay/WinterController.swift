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
    /// Панели мыши под декорациями и полоса ⌥-клика (`WinterHitPanel.altStripID`).
    var hits: [Int: WinterHitPanel] = [:]
    /// Что сейчас тащат мышью на этом экране.
    var dragID: Int?
    var screenFrame: NSRect

    init(key: String, displayID: CGDirectDisplayID, nsFrame: NSRect, geometry: WinterScreenGeometry, scale: Double, dark: Bool,
         showInCapture: Bool, seed: Int) {
        self.key = key
        self.displayID = displayID
        screenFrame = nsFrame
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
    /// Экраны для оверлеев. Тесты без живых экранов подставляют пустой список — окна не создаются.
    package var screenSource: () -> [NSScreen] = { NSScreen.screens }
    package var dockSource: WinterDockSource = AXDockSource()
    /// Изменилось состояние (для меню и трансляции).
    package var onChange: [() -> Void] = []
    /// Изменился набор окон «Зимы», которые прячутся из трансляции (панели оверлея и мыши, «Показывать в захвате»).
    package var onWindowsChange: [() -> Void] = []
    private var lastShareHidden: Set<Int> = []
    /// Звук (этап 6). Под тестами — тихий вывод, который только считает запуски.
    package var audioOutput: WinterAudioOutput = WinterTestGuard.underTests ? SilentAudioOutput() : WinterEngineOutput()
    /// «На созвоне» — звук молчит. Подменяется в тестах.
    package var callDetector: () -> Bool = { WinterCallDetector.inCall }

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
    package var windowNumbers: Set<Int> {
        Set(overlays.values.flatMap { o in [o.panel.windowNumber] + o.hits.values.map(\.windowNumber) }.filter { $0 > 0 })
    }

    /// Окна «Зимы», которые надо прятать из нашей трансляции.
    package var shareHiddenWindowNumbers: Set<Int> { settings.showInCapture ? [] : windowNumbers }

    /// Набор окон для фильтров захвата поменялся — обновить запись экрана и нашу трансляцию.
    private func noteWindows() {
        let now = shareHiddenWindowNumbers
        guard now != lastShareHidden else { return }
        lastShareHidden = now
        AppRouter.shared.refreshRecordingFilter()
        onWindowsChange.forEach { $0() }
    }

    package var isOn: Bool { state != .off }

    // MARK: Состояние

    /// Привести всё в соответствие с настройками и обстоятельствами. Дёшево, можно звать часто.
    package func sync() {
        refreshConditions()
        let newState = WinterPolicy.state(settings: settings, conditions: conditions)
        let changed = newState != state
        if changed { state = newState }
        if newState == .off {
            // Выключенная зима: если ничего не запущено — ни файлов, ни фильтров (sync зовут при каждой смене настроек).
            if hasAnythingRunning { stopEverything() }
        } else {
            startObservers()
            // Скрытую от захвата панель macOS не делает снова видимой — такие панели пересоздаются (сцена сохраняется).
            for (k, o) in overlays where o.panel.isCaptureVisible != settings.showInCapture { teardown(k) }
            rebuildScreens()
            applyState()
        }
        updateSound()
        noteWindows()
        if changed { onChange.forEach { $0() } }
    }

    // MARK: Звук (этап 6)

    private let soundBridge = WinterSoundBridge()
    private var soundStopTimer: Timer?
    private var inCall = false
    private var lastRoll: Double?
    private var lastShed = 0
    private var crunchBoost = 0.0

    /// Звучит, только если включён в настройках, зима идёт и нет созвона.
    package var soundWanted: Bool {
        settings.soundOn && state.isRunning && !inCall && (settings.soundWind + settings.soundCrunch + settings.soundFire) > 0
    }

    package var isSoundPlaying: Bool { audioOutput.isRunning }

    private func updateSound() {
        if settings.soundOn && state.isRunning { inCall = callDetector() }
        if soundWanted {
            soundStopTimer?.invalidate(); soundStopTimer = nil
            var m = soundBridge.mix
            let lv = WinterSoundMix.levels(settings)
            m.master = 1; m.wind = lv.wind; m.crunch = lv.crunch; m.fire = lv.fire
            soundBridge.mix = m
            if !audioOutput.isRunning { audioOutput.start(bridge: soundBridge) }
        } else {
            stopSound(now: false)
        }
    }

    /// Тихо гаснет за 1.5 с, потом вывод останавливается (без щелчка).
    private func stopSound(now immediately: Bool) {
        var m = soundBridge.mix
        m.master = 0
        soundBridge.mix = m
        guard audioOutput.isRunning else { return }
        if immediately {
            soundStopTimer?.invalidate(); soundStopTimer = nil
            audioOutput.stop()
            return
        }
        guard soundStopTimer == nil else { return }
        soundStopTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.soundStopTimer = nil
                if !self.soundWanted { self.audioOutput.stop() }
            }
        }
    }

    /// Каждый кадр: порыв ветра и хруст (катят ком, снег срывается с окна) на экране, где работают.
    private func feedSound(_ o: ScreenOverlay, gust: Double, dt: Double) {
        guard audioOutput.isRunning, o === targetOverlay else { return }
        let roll = o.scene.decor.items.reduce(0.0) { $0 + $1.roll }
        let rolled = lastRoll.map { abs(roll - $0) } ?? 0
        lastRoll = roll
        let shed = o.scene.shed.parts.count
        if shed > lastShed + 3 { crunchBoost = min(30, crunchBoost + Double(shed - lastShed) * 0.6) }
        lastShed = shed
        crunchBoost *= exp(-dt * 2.5)
        var m = soundBridge.mix
        m.gust = min(1, max(0, gust / 1.4))
        m.crunchRate = min(16, (dt > 0 ? rolled / dt : 0) * 2.2) + crunchBoost
        soundBridge.mix = m
    }

    private func applyState() {
        let calm = { if case let .running(_, c) = state { return c } else { return false } }()
        let targets = overlays.values.map { SnowField.target(width: $0.scene.size.width, height: $0.scene.size.height, settings: settings) }
        let budget = SnowField.budget(targets: targets)
        for (o, n) in zip(overlays.values, budget) {
            o.flakeCount = n
        }
        switch state {
        case let .running(perf, _):
            for o in overlays.values where !o.hiddenForFullscreen { o.startLink(fps: perf.frameRate) }
            schedulePoll(after: 0)
        case .paused:
            pollTimer?.invalidate()
            pollTimer = nil
            for o in overlays.values {
                closeHits(o)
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
        if before != conditions { sync() } else { updateSound() }
        if Date().timeIntervalSince(lastSave) > 30, state.isRunning { saveScene() }
        autoVisit()
        autoGlow()
    }

    // MARK: Гости (этап 4)

    private var nextGuestVisit: Double?
    private var guestRandom = WinterRandom(seed: 4711)

    /// Сами заходят раз в `guestInterval` минут (±20 %), если гости включены и есть место.
    private func autoVisit() {
        guard state.isRunning, settings.guestsAuto, !settings.guestKinds.isEmpty else { nextGuestVisit = nil; return }
        let t = now, period = Double(settings.guestInterval) * 60
        guard let next = nextGuestVisit else { nextGuestVisit = t + period * (0.4 + 0.3 * guestRandom.next()); return }
        guard t >= next else { return }
        nextGuestVisit = t + period * (0.8 + 0.4 * guestRandom.next())
        let kind = settings.guestKinds[Int(guestRandom.next() * Double(settings.guestKinds.count)) % settings.guestKinds.count]
        callGuest(kind)
    }

    /// Гостей сейчас на всех экранах.
    package var guestCount: Int { overlays.values.reduce(0) { $0 + $1.scene.guests.count } }

    package func canCallGuest(_ kind: GuestKind) -> Bool {
        state.isRunning && WinterConstants.maxGuests - guestCount >= (kind == .bullfinches ? 2 : 1)
    }

    /// «Позвать гостей ›»: гость приходит на экран, где сейчас работают.
    package func callGuest(_ kind: GuestKind) {
        guard canCallGuest(kind), let o = targetOverlay else { return }
        o.scene.spawnGuest(kind, time: now)
    }

    // MARK: Сияющие звери (этап 5)

    private var nextGlowVisit: Double?
    private var glowRandom = WinterRandom(seed: 8123)
    private var glowPrewarmed: Set<String> = []

    /// Приходят сами раз в `glowInterval` минут (±20 %); «только по вызову» — `glowAuto = false`.
    private func autoGlow() {
        guard state.isRunning, settings.glowAuto, !settings.glowKinds.isEmpty else { nextGlowVisit = nil; return }
        let t = now, period = Double(settings.glowInterval) * 60
        guard let next = nextGlowVisit else {
            nextGlowVisit = t + period * (0.5 + 0.3 * glowRandom.next())
            if let o = targetOverlay { prewarmGlow(dark: o.renderer.isDark) }
            return
        }
        guard t >= next else { return }
        nextGlowVisit = t + period * (0.8 + 0.4 * glowRandom.next())
        summonGlow(nil)
    }

    /// Можно позвать: зима идёт и на экране, где работают, нет зверя.
    package var canSummonGlow: Bool { state.isRunning && (targetOverlay.map { $0.scene.glow.beast == nil } ?? false) }

    /// «Сияющие звери › Позвать случайного» (kind == nil) или конкретного.
    package func summonGlow(_ kind: GlowKind?) {
        guard canSummonGlow, let o = targetOverlay else { return }
        let pool = settings.glowKinds.isEmpty ? GlowKind.allCases : settings.glowKinds
        let k = kind ?? pool[Int(glowRandom.next() * Double(pool.count)) % pool.count]
        prewarmGlow(dark: o.renderer.isDark)
        o.scene.summonGlow(k, time: now)
    }

    /// Части из света готовятся один раз на тему — заранее и не на главном потоке, чтобы первый кадр не дёрнулся.
    private func prewarmGlow(dark: Bool) {
        let key = dark ? "d" : "l"
        guard !glowPrewarmed.contains(key) else { return }
        glowPrewarmed.insert(key)
        DispatchQueue.global(qos: .utility).async {
            for k in GlowKind.allCases { GlowPainter.prewarm(k, dark: dark) }
        }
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
        screenSource().compactMap { s in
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
                o.screenFrame = screen.frame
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
            o.panel.orderFrontRegardlessOnScreen("Зима")
            pollNow()
        }
    }

    private func teardown(_ key: String) {
        guard let o = overlays.removeValue(forKey: key) else { return }
        saved.screens[key] = o.scene.saved
        closeHits(o)
        o.stopLink()
        o.panel.orderOut(nil)
        o.panel.close()
    }

    /// Что-то от включённой зимы ещё живо: оверлеи, таймеры, наблюдатели, звук.
    private var hasAnythingRunning: Bool {
        !overlays.isEmpty || pollTimer != nil || slowTimer != nil || !observers.isEmpty || !distributedObservers.isEmpty
            || appearanceObservation != nil || audioOutput.isRunning
    }

    private func stopEverything() {
        stopSound(now: true)
        // Сцену пишем, только если были оверлеи: иначе сохранять нечего.
        if !overlays.isEmpty { saveScene() }
        for k in Array(overlays.keys) { teardown(k) }
        pollTimer?.invalidate(); pollTimer = nil
        slowTimer?.invalidate(); slowTimer = nil
        for o in observers { NotificationCenter.default.removeObserver(o); NSWorkspace.shared.notificationCenter.removeObserver(o) }
        for o in distributedObservers { DistributedNotificationCenter.default().removeObserver(o) }
        observers.removeAll()
        distributedObservers.removeAll()
        appearanceObservation = nil
        noteWindows()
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
                if hide { o.stopLink(); o.panel.orderOut(nil) } else { o.panel.orderFrontRegardlessOnScreen("Зима") }
            }
            if case let .running(perf, _) = state, !hide { o.startLink(fps: perf.frameRate) }
            if !state.isRunning {
                o.renderer.render(scene: o.scene, garland: garland(for: o), time: t, gust: 0, calm: true, drawSnow: false)
            }
            updateHits(o)
        }
        if state.isRunning { schedulePoll(after: interval) }
    }

    // MARK: Кадр

    fileprivate func frame(_ o: ScreenOverlay, dt: Double) {
        let t = now
        let running = state.isRunning
        let calm = { if case let .running(_, c) = state { return c } else { return true } }()
        let mouse = NSEvent.mouseLocation
        o.scene.cursor = o.screenFrame.contains(mouse) ? local(mouse, in: o) : nil
        o.scene.step(dt: dt, time: t, settings: settings, running: running, calm: calm, flakeCount: o.flakeCount)
        let wind = WinterWindState.at(time: t, settings: settings, calm: calm)
        feedSound(o, gust: wind.gust, dt: dt)
        o.renderer.glowBrightness = settings.glowAlpha
        o.renderer.glowLight = settings.glowLight
        o.renderer.render(scene: o.scene, garland: garland(for: o, calm: calm), time: t, gust: wind.gust, calm: calm,
                          drawSnow: running && settings.snowOn)
        updateHits(o)
    }

    // MARK: Мышь (этап 3)

    /// Панели мыши — ровно под видимыми декорациями; полоса над сугробом — только пока зажат ⌥.
    /// На паузе, над полноэкранной программой и без зимы панелей нет.
    private func updateHits(_ o: ScreenOverlay) {
        var want: [Int: CGRect] = [:]
        if state.isRunning, !o.hiddenForFullscreen {
            for h in o.scene.decorHitRects { want[h.id] = h.rect }
            for h in o.scene.guestHitRects { want[h.id] = h.rect }
            let option = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if option.contains(.option), !option.contains(.command), let strip = o.scene.altClickStrip { want[WinterHitPanel.altStripID] = strip }
            // Тащат — панель держится, даже если ⌥ отпустили или декорация на миг скрылась.
            if let d = o.dragID, want[d] == nil, let p = o.hits[d] { want[d] = local(p.frame, in: o) }
            if o.dragID != nil, want[WinterHitPanel.altStripID] == nil, let p = o.hits[WinterHitPanel.altStripID] {
                want[WinterHitPanel.altStripID] = local(p.frame, in: o)
            }
        }
        var removedHit = false
        for (id, p) in o.hits where want[id] == nil || p.isCaptureVisible != settings.showInCapture {
            if o.dragID == id, want[id] != nil { continue }
            p.orderOut(nil)
            p.close()
            o.hits[id] = nil
            removedHit = true
        }
        if removedHit { noteWindows() }
        for (id, r) in want {
            let frame = NSRect(x: o.screenFrame.minX + r.minX, y: o.screenFrame.maxY - r.maxY, width: r.width, height: r.height)
            if let p = o.hits[id] {
                if abs(p.frame.minX - frame.minX) > 0.5 || abs(p.frame.minY - frame.minY) > 0.5
                    || abs(p.frame.width - frame.width) > 0.5 || abs(p.frame.height - frame.height) > 0.5 {
                    p.setFrame(frame, display: false)
                }
            } else {
                let p = WinterHitPanel(decorID: id, frame: frame, showInCapture: settings.showInCapture)
                p.hitDelegate = self
                o.hits[id] = p
                p.orderFrontRegardlessOnScreen("Зима: мышь")
                noteWindows()
            }
        }
    }

    private func closeHits(_ o: ScreenOverlay) {
        let had = !o.hits.isEmpty
        for p in o.hits.values { p.orderOut(nil); p.close() }
        o.hits.removeAll()
        o.dragID = nil
        if had { noteWindows() }
    }

    private func local(_ r: NSRect, in o: ScreenOverlay) -> CGRect {
        CGRect(x: r.minX - o.screenFrame.minX, y: o.screenFrame.maxY - r.maxY, width: r.width, height: r.height)
    }

    private func local(_ p: NSPoint, in o: ScreenOverlay) -> CGPoint {
        CGPoint(x: p.x - o.screenFrame.minX, y: o.screenFrame.maxY - p.y)
    }

    private func overlay(of panel: WinterHitPanel) -> ScreenOverlay? {
        overlays.values.first { $0.hits[panel.decorID] === panel }
    }

    // MARK: Декорации из меню

    /// Экран для новых декораций: где сейчас активное окно, иначе первый.
    private var targetOverlay: ScreenOverlay? {
        if let id = NSScreen.main?.displayID, let o = overlays.values.first(where: { $0.displayID == id }) { return o }
        return overlays.values.sorted { $0.key < $1.key }.first
    }

    package var canAddSnowman: Bool { state.isRunning && (targetOverlay.map { $0.scene.decor.snowmanCount < WinterConstants.maxSnowmen } ?? false) }
    package var canAddTree: Bool { state.isRunning && (targetOverlay.map { $0.scene.decor.treeCount < WinterConstants.maxTrees } ?? false) }
    /// Панели мыши всех экранов (тесты).
    package var hitPanels: [WinterHitPanel] { overlays.values.flatMap { Array($0.hits.values) } }
    /// Сцены экранов (тесты, снимки).
    package var scenes: [WinterScene] { overlays.values.sorted { $0.key < $1.key }.map(\.scene) }
    /// Обновить панели мыши сейчас (тесты; в программе — каждый кадр и опрос).
    package func refreshHits() { for o in overlays.values { updateHits(o) } }

    package var hasDecorations: Bool { overlays.values.contains { !$0.scene.decor.items.isEmpty } }

    /// «Слепить снеговика»: ком на свободном месте земли — дальше его катают мышью.
    package func addSnowman() {
        guard state.isRunning, let o = targetOverlay else { return }
        o.scene.addBall(time: now)
        updateHits(o)
    }

    /// «Добавить ёлку».
    package func addTree() {
        guard state.isRunning, let o = targetOverlay else { return }
        o.scene.addTree(time: now)
        updateHits(o)
    }

    /// «Убрать декорации»: снеговики и ёлки тают, сугробы расчищаются; снегопад и гирлянда остаются.
    package func removeDecorations() {
        let t = now
        for o in overlays.values {
            closeHits(o)
            o.scene.removeAllDecor(time: t)
        }
        if !state.isRunning {
            for o in overlays.values where !o.hiddenForFullscreen { o.startLink(fps: 30) }
            DispatchQueue.main.asyncAfter(deadline: .now() + max(WinterConstants.clearSeconds, WinterConstants.decorMeltSeconds) + 0.2) { [weak self] in self?.sync() }
        }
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

extension WinterController: WinterHitDelegate {
    package func hitBegan(panel: WinterHitPanel, at point: NSPoint, clickCount: Int) {
        guard state.isRunning, let o = overlay(of: panel) else { return }
        let p = local(point, in: o)
        if panel.decorID == WinterHitPanel.altStripID {
            // ⌥-клик по сугробу: ком появляется под курсором, и его сразу можно катать.
            guard let id = o.scene.addBall(atX: Double(p.x), time: now) else { return }
            o.scene.beginDrag(id, at: p)
            o.dragID = WinterHitPanel.altStripID
        } else if panel.decorID >= WinterConstants.guestHitBase {
            // Гостя не таскают: на клик он отзывается (птица перелетает, лиса ныряет в снег).
            o.scene.pokeGuest(panel.decorID - WinterConstants.guestHitBase, time: now)
            o.dragID = nil
        } else if clickCount >= 2 {
            o.scene.destroyDecor(panel.decorID, time: now)
            o.dragID = nil
        } else {
            o.scene.beginDrag(panel.decorID, at: p)
            o.dragID = panel.decorID
        }
    }

    package func hitDragged(panel: WinterHitPanel, to point: NSPoint) {
        guard let o = overlay(of: panel), o.dragID != nil else { return }
        o.scene.dragDecor(to: local(point, in: o), time: now)
    }

    package func hitEnded(panel: WinterHitPanel) {
        guard let o = overlay(of: panel), o.dragID != nil else { return }
        o.scene.endDrag(time: now)
        o.dragID = nil
        updateHits(o)
    }
}
