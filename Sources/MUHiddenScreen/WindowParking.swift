import AppKit
import ApplicationServices
import MUCore

/// Чистые правила для убранных окон.
public enum ParkingRules {
    /// Дисплей — как экран, с которого убирают окно: место и размер совпадают, окно не сжимается.
    static let smallest = CGSize(width: 1024, height: 768)
    /// Последнее окно вернули: дисплей ещё немного живёт, чтобы экран не мигал при каждом «убрать» и «вернуть».
    static let idleLimit = WarmDisplayRules.idleLimit
    /// Набор мониторов другой столько проверок подряд — это не миг перестройки.
    static let changedChecks = 3

    static func displaySize(for frame: CGRect, physical: [CGRect]) -> CGSize {
        let home = physical.max { area(frame, $0) < area(frame, $1) } ?? CGRect(origin: .zero, size: smallest)
        return CGSize(width: max(smallest.width, home.width, frame.width).rounded(.up), height: max(smallest.height, home.height, frame.height).rounded(.up))
    }

    static func place(_ frame: CGRect, in hidden: CGRect, physical: [CGRect]) -> CGPoint {
        let home = physical.max { area(frame, $0) < area(frame, $1) } ?? frame
        return HiddenWindowRules.placement(of: frame, from: home, into: hidden)
    }

    /// Куда вернуть: на прежнее место, а если того монитора уже нет — на главный.
    static func home(_ frame: CGRect, physical: [CGRect]) -> CGPoint? {
        if physical.contains(where: { area(frame, $0) > 0 }) { return frame.origin }
        return physical.first.map { CGPoint(x: $0.minX + 40, y: $0.minY + 60) }
    }

    /// Чужие окна на нашем дисплее: там их не увидеть и не закрыть. Например, программа открыла рядом с убранным новое.
    static func strays(_ windows: [HiddenWindowInfo], on hidden: CGRect, parked: Set<CGWindowID>, selfPID: pid_t) -> [HiddenWindowInfo] {
        WarmDisplayRules.strayWindows(windows, on: hidden, selfPID: selfPID).filter { !parked.contains($0.id) }
    }

    private static func area(_ a: CGRect, _ b: CGRect) -> CGFloat { HiddenWindowRules.visibleArea(a, b) }
}

/// Обращения к системе (в тестах — подмена: ни дисплеев, ни чужих окон).
@MainActor
struct ParkingSystem {
    var host: () -> DisplayHosting = { HelperDisplayHost(isParking: true) }
    /// Поставить дисплей за угол раскладки; рамка — где он встал.
    var settle: (CGDirectDisplayID) -> CGRect = { HiddenScreenLayout.place($0, origin: HiddenScreenLayout.cornerOrigin($0)).rect }
    var physical: () -> [CGRect] = { HiddenDisplay.physicalDisplays(excluding: kCGNullDirectDisplay) }
    var bounds: (CGDirectDisplayID) -> CGRect = { CGDisplayBounds($0) }
    /// Окна на экране.
    var windows: () -> [HiddenWindowInfo] = { WindowMover().allWindows() }
    /// Окно, даже если на экране его сейчас нет; nil — закрыто.
    var find: (CGWindowID) -> HiddenWindowInfo? = { WindowMover().window($0) }
    /// Программа выбрана в «Скрытом экране», и он включён: на настоящем мониторе её окон быть не должно. nil — программа неизвестна.
    var isSecret: (String?) -> Bool = { ParkingSystem.isSecret($0) }
    /// Спрятать программу и дождаться, пока её окна уйдут с экрана.
    var hide: (pid_t) -> Void = { ParkingSystem.hide($0) }
    /// Поставить окно и вернуть ему размер. false — не вышло.
    var move: (HiddenWindowInfo, CGPoint, CGSize) -> Bool = { ParkingSystem.move($0, to: $1, size: $2) }
    /// Окно, которое у программы в фокусе.
    var focused: (pid_t) -> CGWindowID? = { ParkingSystem.focused($0) }
    var front: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var activate: (pid_t) -> Void = { NSRunningApplication(processIdentifier: $0)?.activate() }
    var pointer: () -> CGPoint? = { CGEvent(source: nil)?.location }
    var warp: (CGPoint) -> Void = { CGWarpMouseCursorPosition($0) }
    var canMove: () -> Bool = { AXIsProcessTrusted() }
    var isLocked: () -> Bool = { ScreenLock.isLocked }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var usesTimer = true

    private static func isSecret(_ bundleID: String?) -> Bool {
        let engine = HiddenScreenEngine.shared
        guard [.on, .starting].contains(engine.phase) else { return false }
        return bundleID == nil || engine.options.apps.contains { $0.matches(bundleID: bundleID) }
    }

    private static func hide(_ pid: pid_t) {
        NSRunningApplication(processIdentifier: pid)?.hide()
        let end = ProcessInfo.processInfo.systemUptime + 0.5
        while !WindowMover().windows(pids: [pid]).isEmpty, ProcessInfo.processInfo.systemUptime < end { usleep(10_000) }
    }

    private static func move(_ window: HiddenWindowInfo, to origin: CGPoint, size: CGSize) -> Bool {
        let mover = WindowMover()
        guard case .moved(let now) = mover.moveWindow(id: window.id, pid: window.pid, known: [window], to: origin) else { return false }
        guard MirrorFit.differs(now.size, size), let element = mover.element(for: window.id, pid: window.pid, known: [window]) else { return true }
        mover.resize(element, to: size)
        mover.move(element, to: origin)
        return HiddenWindowRules.arrived(mover.frame(of: element), at: origin)
    }

    private static func focused(_ pid: pid_t) -> CGWindowID? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AXWindowID.of(value as! AXUIElement)
    }
}

/// Окна, убранные с экрана мини-окном Dock: стоят на виртуальном дисплее, поэтому macOS и сама программа считают их видимыми, и
/// картинка живая. Дисплей держит процесс-помощник: Mac Utils упала — дисплей пропадает, и macOS сама возвращает окна на экран.
/// Об убранных окнах нигде не записано: после перезапуска все они на экране.
@MainActor
public final class WindowParking {
    public static let shared = WindowParking()

    public enum Failure: Error, Equatable { case noAccess, notHere, display, notMoved }

    private struct Parked {
        let pid: pid_t
        let bundleID: String?
        /// Где окно стояло.
        let home: CGRect
        /// Человек уже ушёл из этого окна: следующий переход в него — просьба вернуть.
        var isLeft = false
        /// Просили вернуть, но сейчас нельзя (звонок) или нечем (окна нет на экране): вернём, как только станет можно.
        var wantsBack = false
        /// С какого времени окна нет на экране.
        var awaySince: TimeInterval?
    }

    private enum Back { case done, gone, away, failed }

    /// Состав изменился: окно вернулось само, пропало или дисплей сняли.
    public var onChange: () -> Void = {}
    private let system: ParkingSystem
    private var parked: [CGWindowID: Parked] = [:]
    private var host: DisplayHosting?
    private var displayID = kCGNullDirectDisplay
    private var hidden = CGRect.null
    private var opening: [CheckedContinuation<Bool, Never>] = []
    private var timer: Timer?
    private var monitors: [Any] = []
    private var idleSince: TimeInterval?
    private var layout: [CGRect] = []
    private var layoutMisses = 0
    /// Плавающие окна, которые сдвинуть не вышло: каждую секунду не пробуем.
    private var stuckStrays: Set<CGWindowID> = []

    init(system: ParkingSystem? = nil) { self.system = system ?? ParkingSystem() }

    /// Убранные окна и места, где они стояли (координаты CG).
    public var homes: [CGWindowID: CGRect] { parked.mapValues(\.home) }
    /// Окно остаётся убранным: его программу прячет включённый «Скрытый экран».
    public func isHeld(_ id: CGWindowID) -> Bool { parked[id].map { system.isSecret($0.bundleID) } ?? false }
    var isOpen: Bool { displayID != kCGNullDirectDisplay }

    // MARK: Убрать и вернуть

    public func park(_ id: CGWindowID, pid: pid_t) async -> Failure? {
        guard parked[id] == nil else { return nil }
        guard system.canMove() else { return .noAccess }
        // Свёрнутое, на другом рабочем столе, спрятанное: программа его сейчас не рисует, и двигать его нечем.
        // Окно с дисплея «Скрытого экрана» не трогаем: его старого места на настоящем мониторе нет.
        guard let window = system.windows().first(where: { $0.id == id && $0.pid == pid }), !system.isSecret(window.bundleID) else { return .notHere }
        guard await open(for: window.frame) else { return .display }
        // Пока дисплей появлялся, окно могли закрыть, свернуть или уже убрать.
        guard parked[id] == nil else { return nil }
        guard let window = system.windows().first(where: { $0.id == id && $0.pid == pid }), !system.isSecret(window.bundleID) else { idle(); return .notHere }
        let home = window.frame, physical = system.physical()
        // Полноэкранное окно занимает свой рабочий стол целиком: с него его не унести.
        if physical.contains(home) { idle(); return .notHere }
        guard system.move(window, ParkingRules.place(home, in: hidden, physical: physical), home.size) else {
            _ = system.move(window, home.origin, home.size)
            idle()
            return .notMoved
        }
        parked[id] = Parked(pid: pid, bundleID: window.bundleID, home: home)
        idleSince = nil
        Log.hiddenScreen.info("окно \(id) убрано с экрана, всего \(self.parked.count)")
        giveFocusAway(from: pid)
        onChange()
        return nil
    }

    /// Вернуть на место. false — ещё не вернулось: сейчас нельзя, окна нет на экране или пришлось снять дисплей, и его вернёт macOS.
    @discardableResult
    public func unpark(_ id: CGWindowID) -> Bool {
        guard let item = parked[id], !item.wantsBack else { return false }
        guard !system.isSecret(item.bundleID) else {
            parked[id]?.wantsBack = true
            Log.hiddenScreen.info("окно \(id) остаётся убранным: включён «Скрытый экран»")
            return false
        }
        return giveBack(id, item)
    }

    private func giveBack(_ id: CGWindowID, _ item: Parked) -> Bool {
        switch bringBack(id, item) {
        case .done, .gone:
            parked[id] = nil
            idle()
            onChange()
            return true
        case .away:
            parked[id]?.wantsBack = true
            return false
        case .failed:
            // Снять дисплей — значит показать на настоящем мониторе и остальные. Тайные ждут, и это окно подождёт вместе с ними.
            if parked.contains(where: { $0.key != id && system.isSecret($0.value.bundleID) }) || !secretStrays(system.windows()).isEmpty {
                parked[id]?.wantsBack = true
                return false
            }
            parked[id] = nil
            release("окно не вернулось само")  // l10n: data — причина для журнала
            onChange()
            return false
        }
    }

    /// Выход и выключение: сначала окна на место, потом дисплей.
    public func shutdown() {
        guard host != nil else { return }
        release("выключение")  // l10n: data — причина для журнала
    }

    /// Дисплея сейчас не станет, и macOS выложит его окна на настоящий монитор. Тайные программы прячем целиком, остальные окна — на место.
    private func evacuate(_ items: [CGWindowID: Parked]) {
        let secret = Set(items.values.filter { system.isSecret($0.bundleID) }.map(\.pid) + secretStrays(system.windows()).map(\.pid))
        for pid in secret { system.hide(pid) }
        for (id, item) in items where !secret.contains(item.pid) { _ = bringBack(id, item) }
    }

    private func strays(_ windows: [HiddenWindowInfo]) -> [HiddenWindowInfo] {
        ParkingRules.strays(windows, on: hidden, parked: Set(parked.keys), selfPID: getpid())
    }

    private func secretStrays(_ windows: [HiddenWindowInfo]) -> [HiddenWindowInfo] { strays(windows).filter { system.isSecret($0.bundleID) } }

    private func bringBack(_ id: CGWindowID, _ item: Parked) -> Back {
        let seen = system.windows().first { $0.id == id && $0.pid == item.pid }
        // Свёрнутое и спрятанное тоже двигаем: развернётся оно уже на своём месте.
        guard let window = seen ?? system.find(id), window.pid == item.pid else { return .gone }
        guard let origin = ParkingRules.home(item.home, physical: system.physical()) else { return .failed }
        let isBack = system.move(window, origin, item.home.size)
        Log.hiddenScreen.info("окно \(id) возвращено: \(isBack ? "да" : "нет", privacy: .public)")
        return isBack ? .done : seen == nil ? .away : .failed
    }

    /// Убрали окно, с которым работали: клавиши не должны уходить в невидимое.
    private func giveFocusAway(from pid: pid_t) {
        guard system.front() == pid else { return }
        let next = system.windows().first { $0.layer == 0 && parked[$0.id] == nil && $0.pid != pid && !hidden.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        if let next = next?.pid ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier { system.activate(next) }
    }

    // MARK: Дисплей

    private func open(for frame: CGRect) async -> Bool {
        if isOpen { return true }
        return await withCheckedContinuation { waiting in
            opening.append(waiting)
            guard opening.count == 1 else { return }
            let host = system.host()
            self.host = host
            host.open(size: ParkingRules.displaySize(for: frame, physical: system.physical()), apps: [], onReady: { [weak self, weak host] result in
                guard let self, let host, self.host === host else { return }
                switch result {
                case .success(let id): opened(id)
                case .failure(let error):
                    // Без помощника не прячем: после падения окна остались бы на дисплее умершего процесса.
                    Log.hiddenScreen.error("место для убранных окон не создано: \(String(describing: error), privacy: .public)")
                    release("не создан")  // l10n: data — причина для журнала
                }
            }, onLost: { [weak self, weak host] in
                guard let self, let host, self.host === host else { return }
                lost()
            })
        }
    }

    private func opened(_ id: CGDirectDisplayID) {
        displayID = id
        layout = system.physical()
        hidden = system.settle(id)
        // Перестановка могла сдвинуть и настоящие мониторы.
        layout = system.physical()
        layoutMisses = 0
        idleSince = system.now()
        startWatching()
        finishOpening(true)
    }

    private func finishOpening(_ isOpen: Bool) {
        let waiting = opening
        opening = []
        waiting.forEach { $0.resume(returning: isOpen) }
    }

    /// Дисплей пропал не по нашей воле: окна уже на экране (их перенесла macOS), остаётся поставить их точно на место.
    private func lost() { release("дисплей пропал") }  // l10n: data — причина для журнала

    private func release(_ reason: String) {
        timer?.invalidate()
        timer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        let items = parked
        parked = [:]
        if isOpen { evacuate(items) }
        (displayID, hidden, idleSince, stuckStrays) = (kCGNullDirectDisplay, .null, nil, [])
        host?.close(hiding: false)
        host = nil
        finishOpening(false)
        Log.hiddenScreen.info("место для убранных окон снято: \(reason, privacy: .public)")
        if !items.isEmpty { onChange() }
    }

    private func idle() { if parked.isEmpty, isOpen { idleSince = system.now() } }

    // MARK: Присмотр

    private func startWatching() {
        guard system.usesTimer else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in MainActor.assumeIsolated { self?.guardPointer() } }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in MainActor.assumeIsolated { self?.guardPointer() }; return event }) { monitors.append(monitor) }
    }

    /// Курсор на невидимый дисплей не пускаем.
    func guardPointer() {
        guard isOpen, let now = system.pointer(), hidden.contains(now),
              let back = HiddenScreenGeometry.pullBack(now, hidden: hidden, physical: system.physical()) else { return }
        system.warp(back)
    }

    /// Раз в секунду, пока дисплей есть.
    func check() {
        // За экраном блокировки окна и мониторы ведут себя иначе: разберёмся после.
        guard isOpen, !system.isLocked() else { return }
        let physical = system.physical()
        layoutMisses = Set(physical.map(\.debugDescription)) == Set(layout.map(\.debugDescription)) ? 0 : layoutMisses + 1
        guard layoutMisses < ParkingRules.changedChecks else { return monitorsChanged(physical) }
        // Другой виртуальный дисплей («Скрытый экран») мог сдвинуть наш.
        let bounds = system.bounds(displayID)
        if !bounds.isEmpty { hidden = bounds }
        guardPointer()
        // Мониторы перестраиваются: рамки сейчас ни о чём не говорят.
        guard layoutMisses == 0 else { return }
        let windows = system.windows(), mine = Set(parked.keys), now = system.now()
        for (id, item) in parked {
            if let window = windows.first(where: { $0.id == id && $0.pid == item.pid }) {
                parked[id]?.awaySince = nil
                // Само ушло с нашего дисплея: больше не наше.
                if !window.frame.intersects(hidden) { parked[id] = nil } else if item.wantsBack, !system.isSecret(item.bundleID) { _ = giveBack(id, item) }
            } else if system.find(id)?.pid != item.pid {
                parked[id] = nil
            } else {
                // Свёрнуто, спрятано или на другом рабочем столе: место помним. Просили вернуть, а оно всё не появляется — программа
                // закрыла окно, но держит его в памяти.
                let since = item.awaySince ?? now
                parked[id]?.awaySince = since
                if item.wantsBack, now - since >= ParkingRules.idleLimit { parked[id] = nil }
            }
            guard isOpen else { return }
        }
        if let front = system.front(), parked.values.contains(where: { $0.pid == front }) {
            let focused = system.focused(front)
            for (id, item) in parked where item.pid == front {
                if focused != id { parked[id]?.isLeft = true } else if item.isLeft { unpark(id) }
            }
        } else {
            for id in parked.keys { parked[id]?.isLeft = true }
        }
        guard isOpen else { return }
        var hasSecret = false
        // Только что возвращённое в этом списке ещё на старом месте: оно не чужое.
        for stray in strays(windows) where stray.layer >= 0 && !mine.contains(stray.id) && !stuckStrays.contains(stray.id) {
            if system.isSecret(stray.bundleID) { hasSecret = true; continue }
            guard let origin = ParkingRules.home(CGRect(origin: CGPoint(x: -1e6, y: -1e6), size: .zero), physical: physical),
                  !system.move(stray, origin, stray.frame.size) else { continue }
            // Не сдвинулось — снимаем дисплей, только если на нём нет нужных окон.
            if stray.layer != 0 { stuckStrays.insert(stray.id) } else if parked.isEmpty, secretStrays(windows).isEmpty { return release("на нём чужое окно") }  // l10n: data — причина для журнала
        }
        if parked.count != mine.count {
            idle()
            onChange()
        }
        if parked.isEmpty, !hasSecret, let idleSince, now - idleSince >= ParkingRules.idleLimit { release("давно не нужно") }  // l10n: data — причина для журнала
    }

    /// Мониторы подключили или отключили: места уже другие, прятать дальше ненадёжно. Но тайным окнам на настоящий монитор нельзя.
    private func monitorsChanged(_ physical: [CGRect]) {
        Log.hiddenScreen.info("мониторы изменились: возвращаю убранные окна")
        guard parked.values.contains(where: { system.isSecret($0.bundleID) }) || !secretStrays(system.windows()).isEmpty else { return shutdown() }
        (layout, layoutMisses) = (physical, 0)
        for (id, item) in parked where !item.wantsBack && !system.isSecret(item.bundleID) { _ = giveBack(id, item) }
    }
}
