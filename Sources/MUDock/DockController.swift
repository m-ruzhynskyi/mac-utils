import AppKit
import MUCore
import SwiftUI
import MUDesign
import MUL10n

/// Панели на всех экранах. Состав — из списка окон WindowServer; с «Универсальным доступом» ещё и свёрнутые окна, без
/// служебных, а клик ведёт к окну этого экрана (A1). Без него панель работает, клик открывает программу (S5).
/// Системный Dock и его настройки не меняет.
@MainActor
package final class DockController: ObservableObject {
    package static let shared = DockController()

    /// О перемещении и закрытии чужих окон macOS без Accessibility не сообщает — список перечитывается (D2: до 0,3 с, пока
    /// человек работает; в покое — раз в секунду, `DockPace`).

    private var panels: [CGDirectDisplayID: DockPanel] = [:]
    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var icons: [String: NSImage] = [:]
    private var names: [String: String] = [:]
    private let store: DockSettingsStore
    private let catalog = DockWindowCatalog()
    private let picker = DockPicker()
    /// Подпись под курсором — одна на все панели.
    private let label = DockLabel()
    private let ghost = DockGhost()
    /// Значок, который сейчас тянут.
    private var dragged: (item: DockItem, display: CGDirectDisplayID, place: DockPlace)?
    private var hover = DockHover()
    private var raising: Task<Void, Never>?
    private(set) var states: [DockPanelState] = []
    private var tucked: [CGDirectDisplayID: Tucked] = [:]
    private var leftAt: [CGDirectDisplayID: TimeInterval] = [:]
    private var cursorMonitors: [Any] = []
    private var cursorTimer: Timer?
    private var revealedAt: TimeInterval = 0
    private let apps: DockAppList
    private var appsWatch: NSKeyValueObservation?
    private var pace = DockPace()
    private var refreshedAt: TimeInterval = 0
    private var paused: DockPause = []
    /// Сколько секунд назад трогали мышь или клавиатуру.
    private let input: () -> TimeInterval
    /// Подменяется в тестах: они идут и при заблокированном экране.
    var isScreenLocked: () -> Bool = { DockController.isLocked }
    private var windows: [CGWindowID: DockWindow] = [:]
    private var displays: [DockDisplay] = []
    /// Окна, которые мы сейчас прячем или возвращаем, по программам.
    private var holds: [pid_t: DockHold] = [:]
    private var activeWindow: CGWindowID?
    /// О разрешении спрашиваем один раз за запуск и только по клику.
    private var askedAccess = false
    private let trash: DockTrash
    private let emptier = DockTrashEmptier()
    private let background: DockBackground
    private let backgroundCard = DockBackgroundCard()
    private let system: SystemDock
    private lazy var keeper = DockEdgeKeeper(clamp: { [weak self] in self?.environment.clamp ?? { _, _, _, _ in nil } })
    private var checkedSystem: TimeInterval = 0
    private var retry = DockSystemRetry()
    /// Что нужно от приложения: подключает `DockGlue`.
    package var environment = DockEnvironment()
    package var openSettings: () -> Void = {}
    /// Виджеты: подключает `DockWidgetsGlue`.
    package weak var widgets: DockWidgets?
    /// Окна, убранные с экрана мини-окном.
    package var parking = DockParking()
    /// Окна «Скрытого экрана» из последнего `widgetWindows`.
    private(set) var concealedWindows: Set<CGWindowID> = []
    /// Окна панелей или выбора появились либо исчезли: трансляции пора обновить, что она скрывает.
    package var onWindowsChange: () -> Void = {}
    private var lastWindowNumbers: Set<Int> = []
    /// Видят ли панели зрители трансляции.
    private(set) var exposure = DockExposure()
    @Published package private(set) var isRunning = false
    @Published package var settings: DockSettings {
        didSet {
            guard settings != oldValue else { return }
            store.save(settings)
            // Панель переехала: выбор окна и подпись остались бы у старого края.
            if settings.placements != oldValue.placements {
                picker.close()
                label.hide()
                backgroundCard.close()
                endDrag()
            }
            if settings.showsBackground != oldValue.showsBackground, !settings.showsBackground { background.erase() }
            background.invalidate()
            refresh()
        }
    }

    package init(store: DockSettingsStore = DockSettingsStore(), trash: DockTrash? = nil, system: SystemDock? = nil, apps: DockAppList? = nil, background: DockBackground? = nil,
                 input: @escaping () -> TimeInterval = { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }) {
        self.apps = apps ?? DockAppList()
        self.input = input
        self.background = background ?? DockBackground()
        self.store = store
        self.trash = trash ?? .system
        self.system = system ?? SystemDock()
        settings = store.load()
        catalog.changed = { [weak self] in self?.refresh() }
    }

    /// Включить или выключить; повторный вызов ничего не меняет.
    package func sync(isOn: Bool) {
        guard isOn != isRunning else { return }
        if isOn { start() } else { stop() }
    }

    // MARK: Системный Dock (K1–K8)

    package var systemProblem: SystemDock.Problem? { system.problem }
    /// Автоскрытие системного Dock включили мы — есть что вернуть.
    package var canRestoreSystemDock: Bool { system.needsRestore }
    package var isSystemAutohideOn: Bool { system.isAutohideOn }

    /// Человек согласился (или выключил). Здесь и только здесь macOS может спросить про «Автоматизацию».
    package func setHidesSystemDock(_ isOn: Bool) {
        // Смена настройки перечитает панели: повтор без вопроса не должен опередить эту попытку.
        checkedSystem = ProcessInfo.processInfo.systemUptime
        settings.hidesSystemDock = isOn
        guard isOn else { return restoreSystemDock() }
        hideSystemDock(ask: true)
    }

    package func restoreSystemDock() {
        settings.hidesSystemDock = false
        objectWillChange.send()
        system.restore()
        updateKeeper()
    }

    /// После падения при выключенном Dock: вернуть системный по записи (K4).
    package func recoverSystemDock() {
        guard !isRunning, system.before != nil else { return }
        system.restore()
    }

    private func hideSystemDock(ask: Bool) {
        // Без нашей панели прятать системный нельзя: человек остался бы без Dock.
        guard isRunning else { return }
        Task {
            let outcome = await system.hide(ask: ask)
            // Не вышло по просьбе человека — выключатель честно возвращается; причина видна на странице.
            if outcome == .declined || (ask && outcome == .problem) { settings.hidesSystemDock = false }
            objectWillChange.send()
            updateKeeper()
        }
    }

    /// Раз в секунду: не поменял ли автоскрытие человек (K5).
    private func checkSystemDock() {
        let now = ProcessInfo.processInfo.systemUptime
        guard settings.hidesSystemDock, now - checkedSystem >= 1 else { return }
        checkedSystem = now
        if !system.check() { settings.hidesSystemDock = false }
        // Разрешения не было, но человек включил автоскрытие сам (⌥⌘D).
        // Сразу после входа в систему System Events бывает не готов: пробуем ещё, без вопросов человеку.
        if system.problem != nil, system.isAutohideOn || retry.isDue(now) { hideSystemDock(ask: false) }
    }

    private func updateKeeper() {
        guard isRunning, system.isActive else { return keeper.update(edge: .bottom, displays: [], neighbours: []) }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let edge = system.edge
        let guarded = DockEdgeKeeper.guarded(states, isStreamFront: environment.isStream(front))
        keeper.update(edge: edge, displays: guarded.sorted().map(CGDisplayBounds),
                      neighbours: NSScreen.screens.compactMap(\.displayID).map(CGDisplayBounds))
    }

    /// Номера окон, которые трансляция экрана убирает: выбор окна, подписи и карточки — всегда, панели — если их не разрешили показывать.
    package var windowNumbers: Set<Int> {
        exposure.hiddenNumbers(panels: panels.values.map(\.windowNumber),
                               others: [picker.windowNumber, label.windowNumber, ghost.windowNumber, backgroundCard.windowNumber, emptier.window?.windowNumber ?? 0] + (widgets?.windowNumbers ?? []))
    }

    package var veil: DockVeil {
        DockVeil(isLive: environment.isLive, hideFromViewers: { [environment] in DockVeil.insist(isLive: environment.isLive, hide: environment.hideFromViewers, done: $0) })
    }

    package func noteWindows() {
        let now = windowNumbers
        guard now != lastWindowNumbers else { return }
        lastWindowNumbers = now
        onWindowsChange()
    }

    package func start() {
        guard !isRunning else { return }
        isRunning = true
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.activeSpaceDidChangeNotification) { $0.picker.close(); $0.backgroundCard.close(); $0.holds = [:]; $0.wake(); $0.refresh() }
        for name in [NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            observe(workspace, name) { $0.appsChanged() }
        }
        // Номер закрытой программы достанется другой: её значок не должен остаться.
        observe(workspace, NSWorkspace.didTerminateApplicationNotification) { dock in
            dock.icons = dock.icons.filter { !$0.key.hasPrefix("pid-") }
            dock.appsChanged()
        }
        observe(.default, NSApplication.didChangeScreenParametersNotification) { $0.picker.close(); $0.backgroundCard.close(); $0.wake(); $0.refresh() }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.pause(.asleep, true) }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.pause(.asleep, false) }
        observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")) { $0.pause(.locked, true) }
        observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsUnlocked")) { $0.pause(.locked, false) }
        // Уведомления о запуске и выходе приходят не про всех: у программ без значка их нет.
        appsWatch = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in self?.appsChanged() }
        }
        paused = []
        apps.invalidate()
        startTimer()
        retry = DockSystemRetry(since: ProcessInfo.processInfo.systemUptime)
        // Согласие уже дано; без разрешения при запуске не спрашиваем.
        if settings.hidesSystemDock { hideSystemDock(ask: false) } else if system.before != nil { system.restore() }
    }

    package func stop() {
        guard isRunning else { return }
        isRunning = false
        stopTimer()
        raising?.cancel()
        endDrag()
        picker.close()
        backgroundCard.close()
        background.stop()
        label.hide()
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        appsWatch = nil
        for panel in panels.values { panel.orderOut(nil) }
        panels = [:]
        widgets?.update([], cursor: .zero)
        states = []
        exposure = DockExposure()
        holds = [:]
        tucked = [:]
        leftAt = [:]
        catalog.forget()
        icons = [:]
        // Выключили Dock или выходим: системный — как был. Выбор «прятать» остаётся до следующего включения.
        system.restore()
        updateKeeper()
        noteWindows()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (DockController) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        observers.append((center, token))
    }

    private func startTimer() {
        stopTimer()
        pace.wake(ProcessInfo.processInfo.systemUptime)
        let timer = Timer(timeInterval: DockPace.fast, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.04
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        if pace.isDue(now: now, read: refreshedAt, input: input(), isBusy: isBusy) { refresh() }
    }

    private var isBusy: Bool { picker.target != nil || backgroundCard.display != nil || dragged != nil || !holds.isEmpty }

    /// Что-то произошло: ближайшие секунды опрашиваем часто.
    private func wake() { pace.wake(ProcessInfo.processInfo.systemUptime) }

    private func appsChanged() {
        guard isRunning else { return }
        apps.invalidate()
        background.invalidate()
        // Разблокировка без своего уведомления: впереди снова обычная программа.
        if paused.contains(.locked), !isScreenLocked() { pause(.locked, false) }
        wake()
        refresh()
    }

    /// Экран погас или заблокирован — панелей не видно, опрашивать нечего.
    func pause(_ reason: DockPause, _ isOn: Bool) {
        guard isRunning, isOn != paused.contains(reason) else { return }
        if isOn { paused.insert(reason) } else { paused.remove(reason) }
        if !paused.isEmpty { return stopTimer() }
        apps.invalidate()
        startTimer()
    }

    /// Раз в сколько секунд перечитываем окна; nil — опрос стоит.
    var pollInterval: TimeInterval? {
        timer.map { _ in pace.interval(now: ProcessInfo.processInfo.systemUptime, input: input(), isBusy: isBusy) }
    }

    private func stopTimer() {
        followCursor(false)
        timer?.invalidate()
        timer = nil
        // После таймера: в ответ виджеты могут попросить перерисовку, а перечитывать уже нечего.
        widgets?.update([], cursor: .zero)
    }

    private struct Snapshot {
        var states: [DockPanelState]
        var windows: [DockWindow]
        var activeWindow: CGWindowID?
        var layouts: [DockSpaceLayout]
        var displays: [DockDisplay]
    }

    /// Запрос к WindowServer — доли миллисекунды, поэтому на главном потоке; Accessibility каталог читает в фоне.
    private static func snapshot(environment: DockEnvironment, homes: [CGWindowID: CGRect], settings: DockSettings, catalog: DockWindowCatalog, list: [DockAppList.Entry], trash: DockTrashState?,
                                 holds: inout [pid_t: DockHold], installed: (String) -> String?) -> Snapshot {
        let own = ProcessInfo.processInfo.processIdentifier
        let ownWindows = environment.ownWindows()
        let entries = DockEligible.entries(CGWindowEntry.onScreen(), own: own, windows: ownWindows)
        let withWindow = Set(entries.map(\.pid)).union(ownWindows.isEmpty ? [] : [own]).union(holds.keys)
        let running = list.filter {
            DockEligible.isCandidate($0.policy, isOwn: $0.app.pid == own,
                                     hasWindow: withWindow.contains($0.app.pid) || catalog.hasAway($0.app.pid, isHidden: $0.isHidden))
        }
        let apps = running.map(\.app)
        let layouts = catalog.spaces.layout()
        let displays = NSScreen.screens.compactMap { screen -> DockDisplay? in
            guard let id = screen.displayID else { return nil }
            let uuid = uuid(of: id), space = DockSpaceLayout.of(uuid, in: layouts)
            return DockDisplay(id: id, frame: CGDisplayBounds(id), uuid: uuid, space: space?.current, spaceNumber: space?.number,
                               isFullScreenSpace: space.map { $0.number == nil } ?? false)
        }
        var settings = settings
        // Без закрытых функций режим всегда «только текущий» (S2).
        if layouts.isEmpty { settings.currentSpaceOnly = true }
        let hidden = Set(displays.map(\.id).filter(environment.isHiddenDisplay))
        var chosen: [pid_t: Bool] = [:]
        if !hidden.isEmpty { for app in apps { chosen[app.pid] = environment.isChosenHidden(app.bundleID) } }
        let others = running.filter { $0.app.pid != own }
        var windows = catalog.windows(visible: entries, apps: Dictionary(others.map { ($0.app.pid, $0.isHidden) },
                                                                         uniquingKeysWith: { first, _ in first }),
                                      background: Set(others.filter { $0.policy != .regular }.map(\.app.pid)),
                                      allSpaces: !settings.currentSpaceOnly)
        windows += ownWindows.filter(\.isMinimized).map { DockWindow(id: $0.id, pid: own, frame: $0.frame, isAway: true) }
        let now = ProcessInfo.processInfo.systemUptime
        for (pid, hold) in holds {
            if let held = hold.apply(to: windows, now: now) { windows = held } else { holds[pid] = nil }
        }
        windows = DockWidgetWindows.settingAside(homes, in: windows)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let active = windows.first { $0.pid == front && !$0.isAway && !$0.isElsewhere }?.id
        let states = DockComposer.panels(windows: windows, apps: apps, displays: displays, settings: settings, hidden: hidden, chosen: chosen,
                                         activeWindow: active, trash: trash, installed: installed)
        return Snapshot(states: states, windows: windows, activeWindow: active, layouts: layouts, displays: displays)
    }

    static func uuid(of display: CGDirectDisplayID) -> String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return "display-\(display)" }
        return CFUUIDCreateString(nil, uuid) as String
    }

    private func refresh() {
        // Экран заблокирован: Accessibility отвечает «окон нет», и все они сошли бы за служебные. Состав не трогаем;
        // после разблокировки обновит смена активной программы.
        guard timer != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime, before = states
        refreshedAt = now
        guard !isScreenLocked() else { return }
        var holds = holds
        let snapshot = Self.snapshot(environment: environment, homes: parking.homes(), settings: settings, catalog: catalog, list: apps.list(now: now),
                                     trash: settings.showsTrash ? trash.state() : nil, holds: &holds, installed: { [weak self] in self?.name($0) })
        self.holds = holds
        // «Скрытый экран» убирает Dock на время звонка — нашей панели тоже нет.
        states = environment.isAway() ? [] : withBackground(snapshot.states, now: now)
        // Зрителям — без программ «Скрытого экрана» и без виджетов: на мини-окнах и в «Музыке» — чужие окна. Панель откроется им ниже, уже перерисованной.
        let isLive = environment.isLive(), forViewers = isLive && settings.showsOnStream
        if let request = exposure.before(wants: forViewers, isLive: isLive, now: now) {
            environment.hideFromViewers { [weak self] isHidden in
                if self?.exposure.answered(request, isHidden: isHidden, now: ProcessInfo.processInfo.systemUptime) == true { self?.refresh() }
            }
        }
        if exposure.isClean(wants: forViewers) { states = states.map { $0.cleaned(environment.isChosenHidden) } } else { states = withWidgets(states) }
        windows = Dictionary(snapshot.windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        activeWindow = snapshot.activeWindow
        displays = snapshot.displays
        let screens = Dictionary(NSScreen.screens.compactMap { s in s.displayID.map { ($0, s) } }, uniquingKeysWith: { first, _ in first })
        let wanted = Set(states.map(\.displayID))
        for (id, panel) in panels where !wanted.contains(id) {
            panel.orderOut(nil)
            panels[id] = nil
        }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        for state in states {
            guard let screen = screens[state.displayID] else { continue }
            let panel = panels[state.displayID] ?? DockPanel()
            panels[state.displayID] = panel
            panel.veil = veil
            // Меню — отдельное окно системы: началась трансляция — закрываем, чтобы его не увидели.
            if environment.isLive() { panel.closeMenu() }
            panel.onPointer = { [weak self] in self?.wake(); self?.point() }
            panel.onMenu = { [weak self] in self?.menuOpens() }
            panel.onDrag = { [weak self] in self?.drag($0, on: state.displayID) ?? false }
            panel.update(state, visible: screen.visibleFrame, actions: actions(state))
            let frames = snapshot.windows.filter { !$0.isAway && !$0.isElsewhere }.map { Self.cocoa($0.frame) }
            tucked[state.displayID] = Tucked(isOn: settings.autoHide || state.isCovered || DockReveal.isUnder(panel: panel.dockFrame, windows: frames),
                                             keepsEdge: state.isCovered && environment.isStream(front), screen: screen.frame)
        }
        exposure.after(wants: forViewers)
        tucked = tucked.filter { wanted.contains($0.key) }
        // Кнопку отпустили мимо нас (сменился Space, пропал экран): значок возвращается.
        // Под курсором уже панель другого Space или программа закрылась — отпускать значок некуда.
        if let dragged, NSEvent.pressedMouseButtons & 1 == 0 || !states.contains(where: { state in
            state.displayID == dragged.display && state.place == dragged.place && state.items.contains { $0.id == dragged.item.id }
        }) { endDrag() }
        checkSystemDock()
        updateKeeper()
        // Состав изменился сам — тоже повод смотреть чаще.
        if states != before { pace.wake(now) }
        followCursor(tucked.values.contains { $0.isOn && !$0.keepsEdge })
        reveal()
        point()
        updatePicker()
        updateBackgroundCard()
        updateHover()
        expirePins(snapshot)
        noteWindows()
    }

    package static var isLocked: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow" }

    private struct Tucked { let isOn: Bool, keepsEdge: Bool, screen: CGRect }

    /// Показать или спрятать панели по положению курсора. Список окон не читает — дёшево.
    private func reveal() {
        let cursor = NSEvent.mouseLocation, now = ProcessInfo.processInfo.systemUptime
        revealedAt = now
        let before = panels.mapValues(\.isShown)
        var leaving: TimeInterval?
        for state in states {
            guard let panel = panels[state.displayID], let tucked = tucked[state.displayID] else { continue }
            let wanted = DockReveal.isShown(tucked: tucked.isOn, wasShown: panel.isShown, keepsEdge: tucked.keepsEdge,
                                            isBusy: picker.target?.display == state.displayID || backgroundCard.display == state.displayID || panel.isMenuOpen || dragged?.display == state.displayID
                                                || widgets?.busyDisplay == state.displayID,
                                            cursor: cursor, panel: panel.dockFrame, screen: tucked.screen, placement: state.placement)
            if wanted || !panel.isShown || tucked.keepsEdge {
                leftAt[state.displayID] = nil
                panel.setShown(wanted)
                if wanted { noteWindows() }
            } else if let left = leftAt[state.displayID] {
                if now - left >= DockSlide.hideDelay { panel.setShown(false) } else { leaving = min(leaving ?? left, left) }
            } else {
                leftAt[state.displayID] = now
                leaving = leaving ?? now
            }
        }
        // Виджетам и подписи — сразу, а не со следующим опросом.
        if panels.mapValues(\.isShown) != before { point() }
        // Курсор ушёл и замер: событий больше не будет, а спрятать панель пора.
        if let leaving { revealSoon(max(0.01, leaving + DockSlide.hideDelay - now)) }
    }

    /// Пока панель может прятаться, следим за движениями мыши: по опросу окон она выезжала бы с заметной задержкой.
    private func followCursor(_ isOn: Bool) {
        guard isOn != !cursorMonitors.isEmpty else { return }
        cursorMonitors.forEach(NSEvent.removeMonitor)
        cursorMonitors = []
        cursorTimer?.invalidate()
        cursorTimer = nil
        guard isOn else { return }
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        cursorMonitors = [NSEvent.addGlobalMonitorForEvents(matching: moves) { [weak self] _ in MainActor.assumeIsolated { self?.cursorMoved() } },
                          NSEvent.addLocalMonitorForEvents(matching: moves) { [weak self] event in
                              MainActor.assumeIsolated { self?.cursorMoved() }
                              return event
                          }].compactMap { $0 }
    }

    /// Мышь шлёт до сотни событий в секунду: проверяем не чаще раза в `cursorPause`, последнее движение не теряем.
    private func cursorMoved() {
        let left = revealedAt + Self.cursorPause - ProcessInfo.processInfo.systemUptime
        if left <= 0 { reveal() } else { revealSoon(left) }
    }

    private static let cursorPause: TimeInterval = 0.05

    private func revealSoon(_ delay: TimeInterval) {
        let due = Date(timeIntervalSinceNow: delay)
        if let cursorTimer, cursorTimer.isValid, cursorTimer.fireDate <= due { return }
        cursorTimer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.cursorTimer = nil
                if self.timer != nil { self.reveal() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        cursorTimer = timer
    }

    /// Рамка CG (начало вверху слева главного экрана) → Cocoa.
    private static func cocoa(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX, y: CGDisplayBounds(CGMainDisplayID()).height - frame.maxY, width: frame.width, height: frame.height)
    }

    /// Отклик на наведение: значок под курсором подсвечен, над ним — название. Выбор окон открыт — название уже в нём.
    private func point() {
        guard dragged == nil else { return }
        let cursor = NSEvent.mouseLocation
        var text: (name: String, anchor: CGPoint, state: DockPanelState, visible: CGRect)?
        for state in states {
            guard let panel = panels[state.displayID] else { continue }
            let fit = DockMetrics.fit(state, visible: panel.visibleArea)
            let slot = panel.isShown && !panel.isMenuOpen ? DockMetrics.slot(at: cursor, fit: fit, state: state, panel: panel.dockFrame) : nil
            panel.pointed.set(slot)
            guard let slot, picker.target == nil, backgroundCard.display == nil else { continue }
            let name: String
            switch slot {
            case .item(let index): name = state.items[index].name
            case .rest(let shown): name = L("Ещё программ: %lld", state.items.count - shown)
            case .trash: name = L("Корзина")
            case .background: name = L("Фоновые программы")
            }
            text = (name, DockMetrics.center(slot, iconSize: fit.iconSize, state: state, panel: panel.dockFrame), state, panel.visibleArea)
        }
        updateWidgets(cursor)
        guard let text else { return label.hide() }
        label.veil = veil
        label.show(text.name, anchor: text.anchor, placement: text.state.placement, visible: text.visible)
        noteWindows()
    }

    /// Наведение (A2). Иконку находим по положению курсора: события наведения в панели без фокуса приходят не всегда.
    private func updateHover() {
        let cursor = NSEvent.mouseLocation
        if picker.isHover, let target = picker.target, let dock = panels[target.display]?.dockFrame, !picker.holds(cursor, dock: dock) { picker.close() }
        guard settings.hoverPreview, Permissions.accessibility, NSEvent.pressedMouseButtons == 0,
              !panels.values.contains(where: \.isMenuOpen), dragged == nil, backgroundCard.display == nil else { return hover.spend() }
        var found: (item: DockItem, state: DockPanelState)?
        for state in states {
            guard let panel = panels[state.displayID], panel.isShown,
                  let index = DockMetrics.item(at: cursor, fit: DockMetrics.fit(state, visible: panel.visibleArea), state: state, panel: panel.dockFrame)
            else { continue }
            found = (state.items[index], state)
        }
        guard hover.update(found.map { Self.hoverKey($0.item, $0.state.displayID) }, now: ProcessInfo.processInfo.systemUptime), let found,
              picker.target == nil || picker.isHover else { return }
        // У программы без окон здесь показывать нечего; превью соседней иконки уходит.
        if found.item.windows.isEmpty { picker.close() } else { pick(found.item, state: found.state, isHover: true) }
    }

    private static func hoverKey(_ item: DockItem, _ display: CGDirectDisplayID) -> String { "\(display)-\(item.id)" }

    private func expirePins(_ snapshot: Snapshot) {
        var next = settings
        next.expire(spaces: Set(snapshot.layouts.flatMap(\.all)), displays: Set(snapshot.layouts.map(\.display)), now: Date())
        if next != settings { settings = next }
    }

    private func actions(_ state: DockPanelState) -> DockPanelActions {
        var actions = DockPanelActions(hidesTips: environment.isLive(), icon: { [weak self] in self?.icon($0) ?? NSImage() },
                         open: { [weak self] in self?.click($0, on: state.displayID) },
                         dismiss: { [weak self] in self?.picker.close() },
                         pin: { [weak self] item, scope in
                             guard let id = item.bundleID else { return }
                             self?.settings.pin(id, scope, at: state.place)
                         },
                         unpin: { [weak self] item, scope in if let id = item.bundleID { self?.settings.unpin(id, scope, at: state.place) } },
                         conceal: { [weak self] in
                             guard let id = $0.bundleID else { return }
                             self?.picker.close()
                             self?.settings.setHidden(true, id)
                         },
                         autoHide: DockSwitch(isOn: settings.autoHide) { [weak self] in self?.settings.autoHide.toggle() },
                         hoverPreview: DockSwitch(isOn: settings.hoverPreview) { [weak self] in self?.settings.hoverPreview.toggle() },
                         trash: DockTrashActions(open: { [weak self] in self?.picker.close(); self?.trash.open() },
                                                 drop: { [weak self] in self?.trash.recycle(DockTrash.movable($0)) },
                                                 empty: { [weak self] in self?.emptyTrash() }),
                         settings: { [weak self] in self?.openSettings() },
                         allowWindows: Permissions.accessibility ? nil : { Permissions.requestAccessibility() })
        actions.onStream = DockSwitch(isOn: settings.showsOnStream) { [weak self] in self?.settings.showsOnStream.toggle() }
        actions.background = { [weak self] in self?.toggleBackground(on: state.displayID) }
        actions.widgets = widgetView(state)
        return actions
    }

    // MARK: Перестановка (A4)

    /// Шаг перетаскивания значка; false — тянуть нечего. Файлы сюда не попадают: их перетаскивание ведёт система.
    private func drag(_ step: DockPanel.DragStep, on display: CGDirectDisplayID) -> Bool {
        guard let panel = panels[display], let state = states.first(where: { $0.displayID == display }) else { endDrag(); return false }
        let fit = DockMetrics.fit(state, visible: panel.visibleArea)
        func target(_ item: DockItem, _ point: CGPoint) -> DockDropTarget {
            guard item.isPinned || settings.showsPins else { return .none }
            return DockDrag.target(item, at: point, iconSize: fit.iconSize, state: state, panel: panel.dockFrame)
        }
        switch step {
        case .began(let point):
            guard case .item(let index) = DockMetrics.slot(at: point, fit: fit, state: state, panel: panel.dockFrame),
                  state.items[index].bundleID != nil, state.items[index].bundleID != DockSettings.finder else { return false }
            raising?.cancel()
            picker.close()
            label.hide()
            panels.values.forEach { $0.pointed.set(nil) }
            dragged = (state.items[index], display, state.place)
        case .moved(let point):
            guard let item = dragged?.item else { return false }
            let target = target(item, point)
            panel.drag.set(item.id, target)
            ghost.veil = veil
            ghost.show(icon(item), size: fit.iconSize, center: point)
            if target == .remove {
                label.veil = veil
                let text = DockDrag.scope(item) == .space ? L("Открепить в этом Space")
                    : state.displayUUID == nil ? L("Открепить на всех мониторах") : L("Открепить на этом мониторе")
                label.show(text, anchor: CGPoint(x: point.x, y: point.y + fit.iconSize / 2), placement: .bottom, visible: panel.visibleArea)
            } else { label.hide() }
            noteWindows()
        case .ended(let point):
            guard let item = dragged?.item else { return false }
            let changed = DockDrag.apply(target(item, point), item, items: state.items, place: state.place, to: settings)
            // Сначала новый порядок, потом конец перетаскивания: значок не мелькает на старом месте.
            settings = changed
            endDrag()
            self.point()
        }
        return true
    }

    private func endDrag() {
        guard dragged != nil else { return }
        dragged = nil
        ghost.hide()
        label.hide()
        panels.values.forEach { $0.drag.set(nil, .none) }
    }

    /// Правый клик по панели: превью и подпись закрыли бы меню или остались под ним.
    private func menuOpens() {
        hover.spend()
        picker.close()
        label.hide()
    }

    private func emptyTrash() {
        picker.close()
        label.hide()
        Task { [emptier, trash, environment] in await emptier.run(state: trash.state, isLive: environment.isLive) }
    }

    /// Клик по иконке на панели экрана `display` (A1).
    private func click(_ clicked: DockItem, on display: CGDirectDisplayID) {
        let target = clicked.pid.map { DockPicker.Target(display: display, pid: $0) }
        let isOpen = target != nil && picker.target == target
        hover.spend(Self.hoverKey(clicked, display))
        if isOpen, picker.isHover, clicked.windowCount > 1 { return picker.keep() }
        let wasOpen = isOpen && !picker.isHover
        picker.close()
        // Состав мог измениться с последнего опроса.
        refresh()
        guard !wasOpen, let state = states.first(where: { $0.displayID == display }),
              let item = state.items.first(where: { $0.id == clicked.id }) else { return }
        // Своему окну Accessibility не нужна.
        let canRaise = Permissions.accessibility || item.pid == ProcessInfo.processInfo.processIdentifier
        switch DockClick.of(item, canRaise: canRaise) {
        case .nothing: break
        case .openApp:
            open(item)
            if !canRaise, item.pid != nil, !askedAccess {
                askedAccess = true
                if ScreenOutput.mayShow("Dock: запрос «Универсального доступа»") { Permissions.requestAccessibility() }
            }
        case .raise(let id): raise(id, item)
        case .minimize(let id): minimize(id, item)
        case .pick: pick(item, state: state)
        }
    }

    /// Своё окно: впереди только оно, окна Mac Utils на других экранах остаются на месте.
    private func raiseOwn(_ id: CGWindowID) {
        guard let window = NSApp.windows.first(where: { $0.windowNumber == Int(id) }),
              ScreenOutput.mayShow("Dock: своё окно") else { return }
        if window.isMiniaturized {
            hold(.returning, [id], of: ProcessInfo.processInfo.processIdentifier)
            DockOwnMinimizer.restore(window)
        }
        ScreenOutput.activateApp()
        window.makeKeyAndOrderFrontOnScreen()
        refresh()
    }

    /// Свернуть окно, с которым работают: повторный клик по значку (как панель задач Windows).
    private func minimize(_ id: CGWindowID, _ item: DockItem) {
        guard let pid = item.pid else { return }
        // Прежний подъём не должен развернуть его обратно.
        raising?.cancel()
        if pid == ProcessInfo.processInfo.processIdentifier {
            guard let window = NSApp.windows.first(where: { $0.windowNumber == Int(id) }), DockOwnMinimizer.canMinimize(window),
                  ScreenOutput.mayShow("Dock: свернуть своё окно") else { return }
            hold(.minimizing, [id], of: pid)
            DockOwnMinimizer.minimize(window)
            return refresh()
        }
        guard ScreenOutput.mayShow("Dock: убрать окно") else { return }
        let all = Array(windows.values) + catalog.elsewhere(of: pid).filter { windows[$0.id] == nil }
        let hides = DockPutAway.hidesApp(id, pid: pid, windows: all, displays: displays)
        if hides {
            hold(.hiding, windows.values.filter { $0.pid == pid && !$0.isElsewhere }.map(\.id), of: pid)
            DockAppControl.system.send(.hide, pid)
        }
        raising = Task {
            if hides {
                try? await Task.sleep(nanoseconds: 400_000_000)
                // Спряталась — всё. Есть программы, которые прятаться отказываются: им обычное сворачивание.
                guard !Task.isCancelled, let app = NSRunningApplication(processIdentifier: pid), !app.isHidden else { return catalog.reread(pid) }
            }
            // Пока ждали очереди, кликнули ещё раз или выключили Dock.
            guard !Task.isCancelled else { return }
            hold(.minimizing, [id], of: pid)
            if await !DockRaiser.minimize(id, pid: pid) {
                // Следующий клик уже поставил свою поправку — её не трогаем.
                if !Task.isCancelled { holds[pid] = nil }
                Log.window.info("Dock: окно не свёрнуто")
            }
            catalog.reread(pid)
        }
        refresh()
    }

    private func hold(_ kind: DockHold.Kind, _ ids: [CGWindowID], of pid: pid_t) {
        let held = ids.compactMap { windows[$0] }.sorted { $0.id < $1.id }
        holds[pid] = held.isEmpty ? nil : DockHold(kind, windows: held, since: ProcessInfo.processInfo.systemUptime)
    }

    private func mayPost(_ pid: pid_t) -> Bool { !environment.isStream(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier) }

    private func raise(_ id: CGWindowID, _ item: DockItem, isElsewhere: Bool = false) {
        guard let pid = item.pid else { return }
        let elsewhere = isElsewhere || windows[id]?.isElsewhere == true
        // Действует последний клик: прежний подъём не должен вернуть фокус своему окну.
        raising?.cancel()
        if pid == ProcessInfo.processInfo.processIdentifier { return raiseOwn(id) }
        // Убранное с экрана сначала возвращаем на место: поднимать там, где его не видно, незачем.
        if parking.homes()[id] != nil {
            // Во время звонка окно остаётся невидимым, и клавиши в него уходить не должны.
            if parking.isHeld(id) { return Log.window.info("Dock: убранное окно не показано, включён «Скрытый экран»") }
            parking.unpark(id)
            refresh()
        }
        if windows[id]?.isAway == true {
            // Спрятанная программа возвращает все свои окна, свёрнутое — только одно.
            let isHidden = NSRunningApplication(processIdentifier: pid)?.isHidden ?? false
            hold(.returning, isHidden ? windows.values.filter { $0.pid == pid && $0.isAway }.map(\.id) : [id], of: pid)
        }
        raising = Task {
            let result = await DockRaiser.raise(id, pid: pid, mayPost: mayPost(pid))
            guard result != .cancelled, !Task.isCancelled else { return }
            if result != .raised { Log.window.info("Dock: окно не поднято: \(result.rawValue, privacy: .public)") }
            // Окна невидимого Space Accessibility не отдаёт: открываем программу, Space переключит macOS.
            // Программа так и не вышла вперёд — открываем её обычным путём: клик не должен пропасть.
            if elsewhere && result == .notFound || result == .notFront { open(item) }
            refresh()
        }
    }

    private func pick(_ item: DockItem, state: DockPanelState, isHover: Bool = false) {
        guard let pid = item.pid, let panel = panels[state.displayID], panel.isShown, let index = state.items.firstIndex(of: item) else { return }
        let fit = DockMetrics.fit(state, visible: panel.visibleArea)
        let model = DockPickerModel(appName: item.name, icon: icon(item), cards: cards(item), showsImages: Permissions.screenRecording)
        if pid != ProcessInfo.processInfo.processIdentifier { catalog.reread(pid) }
        label.hide()
        picker.veil = veil
        picker.open(DockPicker.Target(display: state.displayID, pid: pid), model: model,
                    anchor: DockMetrics.iconCenter(min(index, fit.shown), iconSize: fit.iconSize, state: state, panel: panel.dockFrame),
                    placement: state.placement, visible: panel.visibleArea, isHover: isHover) { [weak self] id in
            self?.hover.spend()
            self?.picker.close()
            self?.raise(id, item)
        }
        noteWindows()
    }

    private func updatePicker() {
        guard let target = picker.target else { return }
        let state = panels[target.display]?.isShown == true ? states.first { $0.displayID == target.display } : nil
        guard let item = state?.items.first(where: { $0.pid == target.pid }) else { return picker.close() }
        picker.update(cards(item))
    }

    private func cards(_ item: DockItem) -> [DockCard] {
        guard let pid = item.pid else { return [] }
        let own = pid == ProcessInfo.processInfo.processIdentifier
            ? Dictionary(environment.ownWindows().map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first }) : [:]
        return item.windows.map { DockCard(id: $0, title: own[$0] ?? catalog.title($0, pid: pid), isAway: windows[$0]?.isAway ?? false, isActive: $0 == activeWindow) }
    }

    private func icon(_ item: DockItem) -> NSImage {
        if let icon = icons[item.id] { return icon }
        let icon = item.pid.flatMap { NSRunningApplication(processIdentifier: $0)?.icon }
            ?? item.bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.map { NSWorkspace.shared.icon(forFile: $0.path) }
        // Программы нет: запасной значок не запоминаем — её могут поставить снова.
        guard let icon else { return NSImage(systemSymbolName: "questionmark.app", accessibilityDescription: nil) ?? NSImage() }
        if icons.count > 200 { icons = [:] }
        icons[item.id] = icon
        return icon
    }

    /// Имя закреплённой программы, пока она не запущена.
    private func name(_ bundleID: String) -> String? {
        if let name = names[bundleID] { return name }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        names[bundleID] = name
        return name
    }

    /// Имя и значок для списка в настройках. Программу удалили — остаётся её код: убрать из списка всё равно можно.
    package func appInfo(_ bundleID: String) -> (name: String, icon: NSImage) {
        (name(bundleID) ?? bundleID, icon(DockItem(pid: nil, bundleID: bundleID, name: "", windows: [], isActive: false, isPinned: true)))
    }

    /// Запустить программу или перейти к ней. Через «открыть», а не `activate()`: фоновой программе macOS 14+ может не
    /// дать активировать чужую. Какое окно выйдет вперёд, решает macOS.
    private func open(_ item: DockItem) {
        raising?.cancel()
        let running = item.pid.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleURL }
        guard let url = running ?? item.bundleID.flatMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }),
              ScreenOutput.mayShow("Dock: переход к программе") else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        // Первый запуск скачанной программы macOS подтверждает у человека: без вопроса клик молча пропал бы.
        configuration.promptsUserIfNeeded = running == nil
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            if let error { Log.window.info("Dock: программа не открылась, код \((error as NSError).code)") }
        }
    }
}

// MARK: - Виджеты

extension DockController {
    /// Состав виджетов изменился: перечитать панели сразу.
    package func widgetsChanged() { if isRunning { refresh() } }

    private func withWidgets(_ states: [DockPanelState]) -> [DockPanelState] {
        guard let widgets else { return states }
        let areas = Dictionary(NSScreen.screens.compactMap { s in s.displayID.map { ($0, s.visibleFrame) } }, uniquingKeysWith: { first, _ in first })
        return states.map { state in
            var state = state
            guard let area = areas[state.displayID] else { return state }
            state.widgets = DockMetrics.widgets(state, visible: area) {
                widgets.span(display: state.displayID, placement: state.placement, iconSize: $0, hasTrash: state.tail > 0, limit: $1)
            }
            return state
        }
    }

    private func widgetView(_ state: DockPanelState) -> ((CGFloat) -> AnyView)? {
        guard let widgets, !state.widgets.isEmpty else { return nil }
        let isLive = environment.isLive()
        return { widgets.view(display: state.displayID, placement: state.placement, baseSize: state.widgets.iconSize, iconSize: $0, hasTrash: state.tail > 0,
                              limit: state.widgets.limit, hidesTips: isLive) }
    }

    private func updateWidgets(_ cursor: CGPoint) {
        widgets?.update(states.compactMap { state in
            guard let panel = panels[state.displayID], !state.widgets.isEmpty else { return nil }
            let size = DockMetrics.fit(state, visible: panel.visibleArea).iconSize
            return DockWidgetStrip(display: state.displayID, frame: DockMetrics.widgets(state, iconSize: size, panel: panel.dockFrame),
                                   panel: panel.dockFrame, visible: panel.visibleArea, placement: state.placement, isShown: panel.isShown,
                                   iconSize: state.widgets.iconSize, limit: state.widgets.limit)
            // Открыт список фоновых: наведение карточку виджета рядом не открывает.
        }, cursor: backgroundCard.display == nil ? cursor : CGPoint(x: -100_000, y: -100_000))
    }

    /// Окна, которые можно показать в мини-окне: обычные окна чужих программ во всех Space, без «Скрытого экрана».
    /// Заголовок пустой, если macOS его не отдаёт. Разрешений не спрашивает.
    /// `known` — окна плиток: без «Универсального доступа» свёрнутые и скрытые находим по номеру.
    package func widgetWindows(known: [CGWindowID] = []) -> [DockWidgetWindow] {
        let own = ProcessInfo.processInfo.processIdentifier
        // Выключенный Dock за программами не следит: список мог устареть.
        if !isRunning { self.apps.invalidate() }
        let running = self.apps.list(now: ProcessInfo.processInfo.systemUptime).filter { $0.policy == .regular && $0.app.pid != own }
        let apps = Dictionary(running.map { ($0.app.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = CGWindowEntry.onScreen()
        let listed = catalog.everywhere(visible: entries, apps: apps.mapValues(\.isHidden))
        let windows = Permissions.accessibility ? listed
            : DockWidgetWindows.adding(CGWindowEntry.described(known), to: listed, apps: Set(apps.keys))
        let displays = Self.widgetDisplays(), homes = parking.homes()
        let hidden = Set(displays.map(\.id).filter { environment.isHiddenDisplay($0) && !parking.isDisplay($0) })
        let open = DockWidgetWindows.open(windows, displays: displays, hidden: hidden,
                                          isChosen: { [environment] in environment.isChosenHidden(apps[$0]?.app.bundleID) })
        concealedWindows = Set(windows.map(\.id)).subtracting(open.map(\.id))
        let titles = CGWindowEntry.titles(open.map(\.id))
        return open.compactMap { window in
            guard let app = apps[window.pid]?.app, let bundleID = app.bundleID else { return nil }
            let title = titles[window.id].flatMap { $0.isEmpty ? nil : $0 } ?? catalog.title(window.id, pid: window.pid)
            return DockWidgetWindow(id: window.id, pid: window.pid, bundleID: bundleID, appName: app.name, title: title,
                                    frame: homes[window.id].map { CGRect(origin: $0.origin, size: window.frame.size) } ?? window.frame,
                                    isOnScreen: !window.isAway && !window.isElsewhere)
        }
    }

    /// Экраны, первый — главный (координаты CG).
    package static func widgetDisplays() -> [DockDisplay] {
        NSScreen.screens.compactMap(\.displayID).map { DockDisplay(id: $0, frame: CGDisplayBounds($0)) }
    }

    /// Экраны, на которых сейчас стоит панель: без скрытого, без «нет» и без остальных при одной панели.
    package func panelDisplays() -> [CGDirectDisplayID] {
        let physical = Self.widgetDisplays().map(\.id).filter { !environment.isHiddenDisplay($0) }
        return (settings.perDisplay ? physical : Array(physical.prefix(1))).filter { settings.placement(Self.uuid(of: $0)) != .none }
    }

    /// Перейти к окну из виджета. Свёрнутое разворачиваем; окно невидимого Space Accessibility не отдаёт — открываем программу,
    /// Space переключит macOS.
    package func show(window: DockWidgetWindow) {
        let item = DockItem(pid: window.pid, bundleID: window.bundleID, name: window.appName, windows: [window.id], isActive: false)
        guard Permissions.accessibility else { return open(item) }
        raise(window.id, item, isElsewhere: !window.isOnScreen)
    }
}

// MARK: - Фоновые программы

extension DockController {
    /// Плитка «Фоновые» и наблюдение за тем, что было впереди. Выключена — ничего не читаем и не помним.
    private func withBackground(_ states: [DockPanelState], now: TimeInterval) -> [DockPanelState] {
        guard settings.showsBackground else { return states }
        background.start()
        let front = NSWorkspace.shared.frontmostApplication.map { (pid: $0.processIdentifier, bundleID: $0.bundleIdentifier) }
        let isSecret = { [environment] (id: String?) in environment.isChosenHidden(id) == true }
        background.note(front: front.flatMap { isSecret($0.bundleID) ? nil : $0 }, uptime: now)
        if background.isDue(uptime: now, isOpen: backgroundCard.display != nil) {
            let list = apps.list(now: now)
            background.scan(list, withWindows: catalog.withWindows(list), settings: settings, own: ProcessInfo.processInfo.processIdentifier, uptime: now, skips: isSecret)
        }
        let tile = background.tile
        return states.map { state in
            var state = state
            state.background = tile
            return state
        }
    }

    private func toggleBackground(on display: CGDirectDisplayID) {
        let wasOpen = backgroundCard.display == display
        picker.close()
        widgets?.closeCard()
        label.hide()
        backgroundCard.close()
        guard !wasOpen, let state = states.first(where: { $0.displayID == display }), state.background != nil, let panel = panels[display] else { return }
        background.invalidate()
        let fit = DockMetrics.fit(state, visible: panel.visibleArea)
        backgroundCard.veil = veil
        let actions = DockBackgroundActions(
            icon: { [weak self] in self?.icon(DockItem($0)) ?? NSImage() },
            close: { [weak self] in
                self?.background.close($0, uptime: ProcessInfo.processInfo.systemUptime)
                self?.refresh()
            },
            keep: { [weak self] in if let id = $0.bundleID { self?.settings.setKept(true, id) } },
            show: { [weak self] in
                self?.backgroundCard.close()
                self?.open(DockItem($0))
            },
            loginItems: { [weak self] in
                self?.backgroundCard.close()
                guard ScreenOutput.mayShow("Dock: «Объекты входа»"), let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") else { return }
                NSWorkspace.shared.open(url)
            })
        backgroundCard.open(DockBackgroundModel(rows: background.rows, watching: watching), actions: actions, on: display,
                            anchor: DockMetrics.center(.background, iconSize: fit.iconSize, state: state, panel: panel.dockFrame), placement: state.placement,
                            visible: panel.visibleArea, isOnTile: { [weak self] in self?.isOnBackgroundTile == true })
        noteWindows()
        refresh()
    }

    private var watching: (days: Int, of: Int)? { background.watchedDays(of: settings.backgroundDays).map { ($0, settings.backgroundDays) } }

    private var isOnBackgroundTile: Bool {
        let cursor = NSEvent.mouseLocation
        return states.contains { state in
            guard let panel = panels[state.displayID], panel.isShown, backgroundCard.display == state.displayID else { return false }
            return DockMetrics.slot(at: cursor, fit: DockMetrics.fit(state, visible: panel.visibleArea), state: state, panel: panel.dockFrame) == .background
        }
    }

    private func updateBackgroundCard() {
        guard let display = backgroundCard.display, let model = backgroundCard.model else { return }
        guard panels[display]?.isShown == true, states.contains(where: { $0.displayID == display && $0.background != nil }) else { return backgroundCard.close() }
        if model.rows != background.rows { model.rows = background.rows }
        let watching = watching
        if model.watching?.days != watching?.days || model.watching?.of != watching?.of { model.watching = watching }
    }
}

/// Что модулю нужно знать от приложения: о «Скрытом экране» и стриме он не знает.
package struct DockEnvironment {
    /// Виртуальный дисплей «Скрытого экрана».
    package let isHiddenDisplay: (CGDirectDisplayID) -> Bool
    /// Выбрана ли программа (bundle id) в «Скрытом экране»; nil — неизвестно.
    package let isChosenHidden: (String?) -> Bool?
    /// Стрим другого ПК. На весь экран держит край себе (там панель задач Windows): наша панель от края не выезжает. И
    /// искусственных нажатий ему не шлём: MU Stream с захваченной мышью передал бы их на ПК, не глядя на координаты.
    package let isStream: (String?) -> Bool

    /// Куда вернуть курсор от края с системным Dock; nil — оставить (`DockEdgeGuard` из «Скрытого экрана»).
    package let clamp: @MainActor (_ point: CGPoint, _ edge: DockPlacement, _ displays: [CGRect], _ neighbours: [CGRect]) -> CGPoint?
    /// Обычные окна самого Mac Utils, в том числе свёрнутые на видимом Space.
    package let ownWindows: () -> [DockOwnWindow]
    /// Идёт трансляция экрана Mac Utils: новое окно зрителям не показываем ни на миг.
    package let isLive: () -> Bool
    /// Убрать наши окна из картинки для зрителей и сообщить, когда это сделано.
    /// Ответ — точно ли окна убраны из картинки.
    package let hideFromViewers: @MainActor (_ done: @escaping @MainActor (Bool) -> Void) -> Void
    /// «Скрытый экран» сейчас убирает Dock с экрана (звонок).
    package let isAway: () -> Bool

    package init(isHiddenDisplay: @escaping (CGDirectDisplayID) -> Bool = { _ in false }, isChosenHidden: @escaping (String?) -> Bool? = { _ in nil },
                 isStream: @escaping (String?) -> Bool = { _ in false }, isAway: @escaping () -> Bool = { false }, ownWindows: @escaping () -> [DockOwnWindow] = { [] },
                 isLive: @escaping () -> Bool = { false }, hideFromViewers: @escaping @MainActor (@escaping @MainActor (Bool) -> Void) -> Void = { $0(true) },
                 clamp: @escaping @MainActor (CGPoint, DockPlacement, [CGRect], [CGRect]) -> CGPoint? = { _, _, _, _ in nil }) {
        self.clamp = clamp; self.isLive = isLive; self.ownWindows = ownWindows; self.hideFromViewers = hideFromViewers
        self.isHiddenDisplay = isHiddenDisplay; self.isChosenHidden = isChosenHidden; self.isStream = isStream; self.isAway = isAway
    }
}

/// Панель одного экрана: не забирает фокус (A6), видна во всех Space; в полноэкранном выезжает от края (D7).
@MainActor
package final class DockPanel: NSPanel {
    private var state: DockPanelState?
    private(set) var visibleArea: CGRect = .zero
    /// Куда панель поставили мы.
    private var placed: CGRect = .zero
    private var language = ""
    private var switches: [Bool] = []
    /// Окно ещё не убрано из трансляции: держим прозрачным.
    private var isVeiled = false
    private var wasOrdered = false
    var veil = DockVeil()
    private var menus = 0
    private weak var openMenu: NSMenu?
    private var slide = DockSlide()
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private let clip = DockPointerView()
    /// Курсор вошёл на панель, сдвинулся или ушёл.
    var onPointer: () -> Void = {} { didSet { clip.changed = onPointer } }
    let pointed = DockPointed()
    let drag = DockDragModel()
    enum DragStep: Equatable { case began(CGPoint), moved(CGPoint), ended(CGPoint) }
    /// Значок тянут; false в ответ на `began` — тянуть нечего, мышь остаётся у содержимого.
    var onDrag: (DragStep) -> Bool = { _ in false }
    private var pressedAt: CGPoint?
    private var isDragging = false
    /// Правый клик по панели: превью и подпись уступают место меню.
    var onMenu: () -> Void = {}
    /// Подменяется в тестах: настоящее меню вышло бы на экран.
    var popUp: (NSMenu, NSEvent, NSView) -> Void = { NSMenu.popUpContextMenu($0, with: $1, for: $2) }
    private var host: FirstMouseHostingView<DockPanelView>?
    /// Панель без запаса у края экрана; окно шире на этот просвет, чтобы она уходила за край, а не обрезалась раньше.
    private(set) var dockFrame: CGRect = .zero
    var isShown: Bool { slide.isShown }
    private var menuObservers: [NSObjectProtocol] = []

    package init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        // Под системным Dock: выехавший по краю экрана, он ложится поверх панели.
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        allowsToolTipsWhenApplicationIsInactive = true
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        contentView = clip
        for (name, step) in [(NSMenu.didBeginTrackingNotification, 1), (NSMenu.didEndTrackingNotification, -1)] {
            menuObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                nonisolated(unsafe) let menu = note.object as? NSMenu
                MainActor.assumeIsolated {
                    // Чужие меню Mac Utils (значок в строке меню) панель не держат.
                    guard let self, step < 0 || self.frame.contains(NSEvent.mouseLocation) else { return }
                    self.menus = max(0, self.menus + step)
                    if step > 0 { self.openMenu = self.openMenu ?? menu } else if self.menus == 0 { self.openMenu = nil }
                }
            })
        }
    }

    deinit { menuObservers.forEach(NotificationCenter.default.removeObserver) }

    package override var canBecomeKey: Bool { false }
    package override var canBecomeMain: Bool { false }
    /// Перетаскивание ловим до содержимого: иначе отпущенная кнопка сработала бы как клик по значку.
    package override func sendEvent(_ event: NSEvent) {
        let point = convertPoint(toScreen: event.locationInWindow)
        switch event.type {
        case .rightMouseDown:
            if showMenu(event) { return }
        case .leftMouseDown where event.modifierFlags.contains(.control):
            (isDragging, pressedAt) = (false, nil)
            if showMenu(event) { return }
        case .leftMouseDown:
            isDragging = false
            pressedAt = point
        case .leftMouseDragged:
            if !isDragging, let start = pressedAt, hypot(point.x - start.x, point.y - start.y) >= DockDrag.threshold {
                isDragging = onDrag(.began(start))
                if !isDragging { pressedAt = nil }
            }
            if isDragging { _ = onDrag(.moved(point)); return }
        case .leftMouseUp:
            pressedAt = nil
            guard isDragging else { break }
            isDragging = false
            if let away = event.releasedAway(in: self) { super.sendEvent(away) }
            _ = onDrag(.ended(point))
            return
        default: break
        }
        super.sendEvent(event)
    }

    /// Меню открываем сами: в macOS 27 `contextMenu` на кнопке SwiftUI правый клик теряет — кнопка забирает его себе, а меню
    /// есть, но не показывается. false — меню здесь нет (идёт трансляция), клик идёт обычным путём.
    private func showMenu(_ event: NSEvent) -> Bool {
        onMenu()
        guard let host, clip.hitTest(event.locationInWindow) === host, let menu = host.menu(for: event) else { return false }
        popUp(menu, event, host)
        return true
    }

    /// Открыто меню панели: пока его не закроют, она не прячется.
    var isMenuOpen: Bool { menus > 0 }
    func closeMenu() { openMenu?.cancelTracking() }

    /// Содержимое и место. Перерисовывает, только если что-то изменилось; показывает панель `setShown`.
    package func update(_ state: DockPanelState, visible: CGRect, actions: DockPanelActions) {
        let switches = [actions.allowWindows != nil, actions.autoHide?.isOn ?? false, actions.hoverPreview?.isOn ?? false, actions.onStream?.isOn ?? false, actions.hidesTips]
        guard state != self.state || visible != visibleArea || switches != self.switches || language != MUL10n.language.rawValue
            // Монитор отключали: macOS могла передвинуть панель сама.
            || frame != placed else { return }
        language = MUL10n.language.rawValue
        self.switches = switches
        self.state = state
        visibleArea = visible
        let view = DockPanelView(state: state, fit: DockMetrics.fit(state, visible: visible), actions: actions, pointed: pointed, drag: drag)
        let host = host ?? FirstMouseHostingView(rootView: view)
        host.rootView = view
        if self.host == nil {
            clip.addSubview(host)
            self.host = host
        }
        host.setFrameSize(host.fittingSize)
        dockFrame = DockMetrics.frame(size: host.frame.size, visible: visible, placement: state.placement)
        var window = dockFrame
        switch state.placement {
        case .left: window.origin.x -= DockMetrics.gap; window.size.width += DockMetrics.gap
        case .right: window.size.width += DockMetrics.gap
        case .bottom, .none: window.origin.y -= DockMetrics.gap; window.size.height += DockMetrics.gap
        }
        setFrame(window, display: true)
        placed = frame
        place()
        invalidateShadow()
    }

    /// Плавно показать или спрятать. Повторный вызов с тем же значением ничего не меняет, обратный — разворачивает движение.
    package func setShown(_ shown: Bool) {
        guard shown != slide.isShown else { return }
        slide.set(shown)
        if shown, !isVisible {
            let isNew = !wasOrdered
            wasOrdered = true
            isVeiled = isNew && veil.isLive()
            place()
            orderFrontRegardlessOnScreen("Dock")
            // Номер у окна появляется только после показа, поэтому сначала показываем прозрачным.
            if isVeiled { veil.hideFromViewers { [weak self] in self?.isVeiled = false; self?.place() } }
        }
        // Под тестами окна на экране нет — двигать нечего.
        guard isVisible else { return settle() }
        hasShadow = false
        guard link == nil else { return }
        lastFrame = 0
        let link = clip.displayLink(target: self, selector: #selector(frameTick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func frameTick(_ link: CADisplayLink) {
        slide.step(lastFrame == 0 ? 0 : link.timestamp - lastFrame)
        lastFrame = link.timestamp
        if slide.isMoving { place() } else { settle() }
    }

    private func settle() {
        link?.invalidate()
        link = nil
        slide.finish()
        place()
        if slide.isShown {
            hasShadow = true
            invalidateShadow()
        } else if isVisible {
            super.orderOut(nil)
        }
    }

    /// «Уменьшить движение»: панель проявляется на месте, без сдвига.
    private func place() {
        guard let host, let state else { return }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let base = CGPoint(x: dockFrame.minX - frame.minX, y: dockFrame.minY - frame.minY)
        let offset = reduce ? .zero : slide.offset(size: dockFrame.size, placement: state.placement)
        host.setFrameOrigin(CGPoint(x: base.x + offset.x, y: base.y + offset.y))
        alphaValue = isVeiled ? 0 : reduce ? slide.eased : 1
    }

    /// Убрать сразу: экран отключили, программа закрывается.
    package override func orderOut(_ sender: Any?) {
        link?.invalidate()
        link = nil
        slide.set(false)
        slide.finish()
        super.orderOut(sender)
    }
}

/// Новое окно во время трансляции держим прозрачным, пока его не уберут из картинки для зрителей.
@MainActor
package struct DockVeil {
    package var isLive: () -> Bool = { false }
    package var hideFromViewers: @MainActor (_ done: @escaping @MainActor () -> Void) -> Void = { $0() }

    package init(isLive: @escaping () -> Bool = { false }, hideFromViewers: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = { $0() }) {
        self.isLive = isLive; self.hideFromViewers = hideFromViewers
    }

    /// Не вышло убрать из картинки — окно остаётся прозрачным, просим снова, пока не выйдет или не кончится эфир.
    package static func insist(isLive: @escaping () -> Bool, hide: @escaping @MainActor (@escaping @MainActor (Bool) -> Void) -> Void,
                               later: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = DockVeil.afterPause, done: @escaping @MainActor () -> Void) {
        hide { isHidden in
            if isHidden || !isLive() { return done() }
            later { isLive() ? insist(isLive: isLive, hide: hide, later: later, done: done) : done() }
        }
    }

    package static let afterPause: @MainActor (@escaping @MainActor () -> Void) -> Void = { again in
        DispatchQueue.main.asyncAfter(deadline: .now() + DockExposure.retry) { MainActor.assumeIsolated { again() } }
    }

    /// Окна, которые трансляция ещё не убрала, и номер последней просьбы о каждом.
    private static let waiting = NSMapTable<NSWindow, NSNumber>.weakToStrongObjects()
    private static var request = 0

    /// Показать новое окно так, чтобы во время трансляции оно не мелькнуло у зрителей. `alpha` — прозрачность после показа.
    /// Повторный показ окна, которое ещё ждёт ответа, прозрачности не меняет.
    package func reveal(_ window: NSWindow, isNew: Bool, alpha: CGFloat = 1, show: () -> Void) {
        let isLive = isLive(), isVeiled = isNew && isLive
        if !isLive { Self.waiting.removeObject(forKey: window) }
        window.alphaValue = isVeiled || Self.waiting.object(forKey: window) != nil ? 0 : alpha
        guard isVeiled else { return show() }
        Self.request += 1
        let request = NSNumber(value: Self.request)
        Self.waiting.setObject(request, forKey: window)
        show()
        hideFromViewers { [weak window] in
            // Окно показали как новое ещё раз: ответ — только на последнюю просьбу.
            guard let window, Self.waiting.object(forKey: window) == request else { return }
            Self.waiting.removeObject(forKey: window)
            window.alphaValue = alpha
        }
    }
}
