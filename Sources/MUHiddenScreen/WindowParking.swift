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
    var windows: () -> [HiddenWindowInfo] = { WindowMover().allWindows() }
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
        /// Где окно стояло.
        let home: CGRect
        /// Человек уже ушёл из этого окна: следующий переход в него — просьба вернуть.
        var isLeft = false
    }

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

    init(system: ParkingSystem? = nil) { self.system = system ?? ParkingSystem() }

    /// Убранные окна и места, где они стояли (координаты CG).
    public var homes: [CGWindowID: CGRect] { parked.mapValues(\.home) }
    var isOpen: Bool { displayID != kCGNullDirectDisplay }

    // MARK: Убрать и вернуть

    public func park(_ id: CGWindowID, pid: pid_t) async -> Failure? {
        guard parked[id] == nil else { return nil }
        guard system.canMove() else { return .noAccess }
        // Свёрнутое, на другом рабочем столе, спрятанное: программа его сейчас не рисует, и двигать его нечем.
        guard let window = system.windows().first(where: { $0.id == id && $0.pid == pid }) else { return .notHere }
        guard await open(for: window.frame) else { return .display }
        // Пока дисплей появлялся, окно могли закрыть, свернуть или уже убрать.
        guard parked[id] == nil else { return nil }
        guard let window = system.windows().first(where: { $0.id == id && $0.pid == pid }) else { idle(); return .notHere }
        let home = window.frame, physical = system.physical()
        // Полноэкранное окно занимает свой рабочий стол целиком: с него его не унести.
        if physical.contains(home) { idle(); return .notHere }
        guard system.move(window, ParkingRules.place(home, in: hidden, physical: physical), home.size) else {
            _ = system.move(window, home.origin, home.size)
            idle()
            return .notMoved
        }
        parked[id] = Parked(pid: pid, home: home)
        idleSince = nil
        Log.hiddenScreen.info("окно \(id) убрано с экрана, всего \(self.parked.count)")
        giveFocusAway(from: pid)
        onChange()
        return nil
    }

    /// Вернуть на место. Не вышло — снимаем дисплей: тогда окна вернёт macOS.
    @discardableResult
    public func unpark(_ id: CGWindowID) -> Bool {
        guard let item = parked.removeValue(forKey: id) else { return false }
        let isBack = bringBack(id, item)
        if !isBack { release("окно не вернулось само") }  // l10n: data — причина для журнала
        idle()
        onChange()
        return isBack
    }

    /// Выход и выключение: сначала окна на место, потом дисплей.
    public func shutdown() {
        guard host != nil else { return }
        let items = parked
        parked = [:]
        for (id, item) in items { _ = bringBack(id, item) }
        release("выключение")  // l10n: data — причина для журнала
        if !items.isEmpty { onChange() }
    }

    private func bringBack(_ id: CGWindowID, _ item: Parked) -> Bool {
        // Окно закрыли — возвращать нечего.
        guard let window = system.windows().first(where: { $0.id == id && $0.pid == item.pid }) else { return true }
        guard let origin = ParkingRules.home(item.home, physical: system.physical()) else { return false }
        let isBack = system.move(window, origin, item.home.size)
        Log.hiddenScreen.info("окно \(id) возвращено: \(isBack ? "да" : "нет", privacy: .public)")
        return isBack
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
    private func lost() {
        let items = parked
        parked = [:]
        release("дисплей пропал")  // l10n: data — причина для журнала
        for (id, item) in items { _ = bringBack(id, item) }
        onChange()
    }

    private func release(_ reason: String) {
        timer?.invalidate()
        timer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        let isChanged = !parked.isEmpty
        (parked, displayID, hidden, idleSince) = ([:], kCGNullDirectDisplay, .null, nil)
        host?.close(hiding: false)
        host = nil
        finishOpening(false)
        Log.hiddenScreen.info("место для убранных окон снято: \(reason, privacy: .public)")
        if isChanged { onChange() }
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
        guard layoutMisses < ParkingRules.changedChecks else {
            // Мониторы подключили или отключили: места уже другие, прятать дальше ненадёжно.
            Log.hiddenScreen.info("мониторы изменились: возвращаю убранные окна")
            return shutdown()
        }
        guardPointer()
        let windows = system.windows(), before = parked.count
        for (id, item) in parked {
            // Закрыто, свёрнуто или само ушло с нашего дисплея: больше не наше.
            guard let window = windows.first(where: { $0.id == id && $0.pid == item.pid }), window.frame.intersects(hidden) else {
                parked[id] = nil
                continue
            }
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
        for stray in ParkingRules.strays(windows, on: hidden, parked: Set(parked.keys), selfPID: getpid()) where stray.layer == 0 {
            guard let origin = ParkingRules.home(CGRect(origin: CGPoint(x: -1e6, y: -1e6), size: .zero), physical: physical) else { continue }
            // Не сдвинулось — снимаем дисплей, только если на нём нет нужных окон.
            if !system.move(stray, origin, stray.frame.size), parked.isEmpty { return release("на нём чужое окно") }  // l10n: data — причина для журнала
        }
        if parked.count != before {
            idle()
            onChange()
        }
        if parked.isEmpty, let idleSince, system.now() - idleSince >= ParkingRules.idleLimit { release("давно не нужно") }  // l10n: data — причина для журнала
    }
}
