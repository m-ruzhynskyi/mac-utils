import AppKit
import ApplicationServices
import MUCore

/// Чистые правила для убранных окон.
public enum ParkingRules {
    /// Сколько пунктов окна остаётся у края: окно, от которого не видно ничего, браузеры перестают рисовать.
    static let strip: CGFloat = 1
    /// Высота полоски: у самого угла окна скругление, там оно прозрачное.
    static let height: CGFloat = 60
    /// Полоски нескольких окон рядом: одно не закрывает другое целиком.
    static let widest: CGFloat = 3
    /// Окна всё нет на экране: пробуем вернуть уже не каждую секунду. Запись держим, пока окно существует.
    static let awayLimit: TimeInterval = 60
    static let awayPause: TimeInterval = 10
    /// Сторож запускает Mac Utils не чаще: падает раз за разом — пусть решает человек.
    static let restartLimit = 2
    static let restartPeriod: TimeInterval = 300

    /// Недавние запуски сторожем (секунды от 1970, по одному в строке).
    static func recentRestarts(_ log: String, now: TimeInterval) -> [Int] {
        log.split(whereSeparator: \.isNewline).compactMap { Int($0) }.filter { abs(now - TimeInterval($0)) < restartPeriod }
    }
    /// Программа уже подвинула окно, а macOS ещё отдаёт прежнюю рамку (обычно 5–20 мс): ждём, но недолго.
    static let settleTries = 50
    static let settlePause: useconds_t = 5000
    /// Набор мониторов другой столько проверок подряд — это не миг перестройки.
    static let changedChecks = 3

    /// Места, где от окна видна только полоска: сначала углы его экрана, потом других.
    static func spots(for frame: CGRect, physical: [CGRect]) -> [CGPoint] {
        let displays = physical.sorted { area(frame, $0) > area(frame, $1) }
        return [strip, 2, widest].flatMap { inset in
            displays.flatMap { display -> [CGPoint] in
                let y = display.maxY - height
                return [CGPoint(x: display.maxX - inset, y: y), CGPoint(x: display.minX - frame.width + inset, y: y)]
            }
        }.filter { isTucked(CGRect(origin: $0, size: frame.size), physical: physical) }
    }

    /// Программа не пускает окно вниз — полоска вдоль края экрана на прежней высоте.
    static func edges(for frame: CGRect, physical: [CGRect]) -> [CGPoint] {
        physical.sorted { area(frame, $0) > area(frame, $1) }.flatMap { display -> [CGPoint] in
            let y = min(max(frame.minY, display.minY), display.maxY - height)
            return [CGPoint(x: display.maxX - strip, y: y), CGPoint(x: display.minX - frame.width + strip, y: y)]
        }.filter { isTucked(CGRect(origin: $0, size: frame.size), physical: physical) }
    }

    /// Запасной дисплей — как экран, с которого убирают окно: место и размер совпадают, окно не сжимается.
    static func displaySize(for frame: CGRect, physical: [CGRect]) -> CGSize {
        let home = physical.max { area(frame, $0) < area(frame, $1) } ?? .zero
        return CGSize(width: max(1024, home.width, frame.width).rounded(.up), height: max(768, home.height, frame.height).rounded(.up))
    }

    static func place(_ frame: CGRect, in hidden: CGRect, physical: [CGRect]) -> CGPoint {
        HiddenWindowRules.placement(of: frame, from: physical.max { area(frame, $0) < area(frame, $1) } ?? frame, into: hidden)
    }

    /// Ни на одном экране не видно ничего шире полоски.
    static func isTucked(_ frame: CGRect, physical: [CGRect]) -> Bool {
        physical.allSatisfy { let part = $0.intersection(frame); return part.isNull || part.width <= widest || part.height == 0 }
    }

    /// Полоску целиком закрыли другие окна: программа решит, что её не видно, и перестанет рисовать.
    static func isCovered(_ frame: CGRect, by front: [CGRect], physical: [CGRect]) -> Bool {
        let parts = physical.map { $0.intersection(frame) }.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
        return parts.allSatisfy { part in
            stride(from: part.minX + 0.5, to: part.maxX, by: 1).allSatisfy { x in
                [0.25, 0.5, 0.75].allSatisfy { share in front.contains { $0.contains(CGPoint(x: x, y: part.minY + part.height * share)) } }
            }
        }
    }

    /// Куда вернуть: на прежнее место, а если того монитора уже нет — на главный.
    static func home(_ frame: CGRect, physical: [CGRect]) -> CGPoint? {
        if physical.contains(where: { area(frame, $0) > 0 }) { return frame.origin }
        return physical.first.map { CGPoint(x: $0.minX + 40, y: $0.minY + 60) }
    }

    private static func area(_ a: CGRect, _ b: CGRect) -> CGFloat { HiddenWindowRules.visibleArea(a, b) }
}

/// Убранное окно в файле: по нему окна возвращаются после падения. Заголовков здесь нет.
struct ParkedWindow: Codable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    let bundleID: String?
    /// Где окно стояло.
    let home: CGRect
    /// Стоит на запасном дисплее. Он пропал — macOS выложила окно куда попало, и на место его надо ставить нам.
    var isOnDisplay: Bool?
}

/// Обращения к системе (в тестах — подмена: чужих окон не трогаем).
@MainActor
struct ParkingSystem {
    var physical: () -> [CGRect] = { HiddenDisplay.physicalDisplays(excluding: kCGNullDirectDisplay) }
    /// Окна на экране, верхние — первыми.
    var windows: () -> [HiddenWindowInfo] = { WindowMover().allWindows() }
    /// Окно, даже если на экране его сейчас нет; nil — закрыто.
    var find: (CGWindowID) -> HiddenWindowInfo? = { WindowMover().window($0) }
    /// Программа выбрана в «Скрытом экране», и он включён: на настоящем мониторе её окон быть не должно. nil — программа неизвестна.
    var isSecret: (String?) -> Bool = { ParkingSystem.isSecret($0) }
    /// Окно сейчас у «Скрытого экрана»: выключится — пусть поставит сразу на прежнее место.
    var handOver: (CGWindowID, CGRect) -> Void = { HiddenScreenEngine.shared.setHome($1, of: $0) }
    /// Поставить окно и вернуть ему размер. false — не вышло.
    var move: (HiddenWindowInfo, CGPoint, CGSize) -> Bool = { ParkingSystem.move($0, to: $1, size: $2) }
    /// Сдвинуть и вернуть размер, а потом спросить у программы, где окно встало: ровно туда, куда просили, она ставит не всегда.
    var tuck: (HiddenWindowInfo, CGPoint) -> CGRect? = { ParkingSystem.tuck($0, to: $1) }
    var pause: () -> Void = { usleep(ParkingRules.settlePause) }
    /// Запасной дисплей: процесс, который его держит, место за углом раскладки и рамка.
    var host: () -> DisplayHosting = { HelperDisplayHost(isParking: true) }
    var settle: (CGDirectDisplayID) -> CGRect = { HiddenScreenLayout.place($0, origin: HiddenScreenLayout.cornerOrigin($0)).rect }
    var bounds: (CGDirectDisplayID) -> CGRect = { CGDisplayBounds($0) }
    /// Спрятать программу и дождаться, пока её окна уйдут с экрана.
    var hide: (pid_t) -> Void = { ParkingSystem.hide($0) }
    var pointer: () -> CGPoint? = { CGEvent(source: nil)?.location }
    var warp: (CGPoint) -> Void = { CGWarpMouseCursorPosition($0) }
    /// Окно, которое у программы в фокусе.
    var focused: (pid_t) -> CGWindowID? = { ParkingSystem.focused($0) }
    var front: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var activate: (pid_t) -> Void = { NSRunningApplication(processIdentifier: $0)?.activate() }
    var canMove: () -> Bool = { AXIsProcessTrusted() }
    var isLocked: () -> Bool = { ScreenLock.isLocked }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var usesTimer = true
    var load: () -> [ParkedWindow] = { AppEnvironment.isRunningTests ? [] : ParkingFile.load() }
    var save: ([ParkedWindow]) -> Void = { if !AppEnvironment.isRunningTests { ParkingFile.save($0) } }
    /// Mac Utils упадёт — запустить её снова, чтобы она вернула окна.
    var guardWindows: (Bool) -> Void = { ParkingFile.guardWindows($0) }

    private static func isSecret(_ bundleID: String?) -> Bool {
        let engine = HiddenScreenEngine.shared
        guard [.on, .starting].contains(engine.phase) else { return false }
        return bundleID == nil || engine.options.apps.contains { $0.matches(bundleID: bundleID) }
    }

    private static func move(_ window: HiddenWindowInfo, to origin: CGPoint, size: CGSize) -> Bool {
        let mover = WindowMover()
        guard case .moved(let now) = mover.moveWindow(id: window.id, pid: window.pid, known: [window], to: origin) else { return false }
        guard MirrorFit.differs(now.size, size), let element = mover.element(for: window.id, pid: window.pid, known: [window]) else { return true }
        mover.resize(element, to: size)
        mover.move(element, to: origin)
        return HiddenWindowRules.arrived(mover.frame(of: element), at: origin)
    }

    private static func tuck(_ window: HiddenWindowInfo, to origin: CGPoint) -> CGRect? {
        let mover = WindowMover()
        guard let element = mover.element(for: window.id, pid: window.pid, known: [window]) else { return nil }
        mover.move(element, to: origin)
        guard let now = mover.frame(of: element), MirrorFit.differs(now.size, window.frame.size) else { return mover.frame(of: element) }
        mover.resize(element, to: window.frame.size)
        mover.move(element, to: origin)
        return mover.frame(of: element)
    }

    private static func hide(_ pid: pid_t) {
        NSRunningApplication(processIdentifier: pid)?.hide()
        let end = ProcessInfo.processInfo.systemUptime + 0.5
        while !WindowMover().windows(pids: [pid]).isEmpty, ProcessInfo.processInfo.systemUptime < end { usleep(10_000) }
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

/// Файл с убранными окнами есть, только пока они убраны.
@MainActor
enum ParkingFile {
    nonisolated static let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Mac Utils/parked-windows.json")
    nonisolated static let restarts = url.deletingLastPathComponent().appending(path: "parked-restarts.txt")
    private static var watcher: Process?
    private static var isTired = false

    static func load(_ url: URL = url) -> [ParkedWindow] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([ParkedWindow].self, from: $0) } ?? []
    }

    static func save(_ windows: [ParkedWindow], to url: URL = url) {
        do {
            guard !windows.isEmpty else {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                return
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(windows).write(to: url, options: .atomic)
        } catch { Log.hiddenScreen.error("список убранных окон не записан: \(error.localizedDescription, privacy: .public)") }
    }

    /// Ждёт конца трубы: она закрывается, когда Mac Utils пропала. Обычный выход снимает сторожа раньше.
    static func guardWindows(_ isOn: Bool) {
        guard isOn else {
            watcher?.terminate()
            watcher = nil
            return
        }
        guard watcher?.isRunning != true, !AppEnvironment.isRunningTests else { return }
        let recent = ParkingRules.recentRestarts((try? String(contentsOf: restarts, encoding: .utf8)) ?? "", now: Date().timeIntervalSince1970)
        guard recent.count < ParkingRules.restartLimit else {
            if !isTired { Log.hiddenScreen.error("Mac Utils падала несколько раз подряд: сторож убранных окон её больше не запускает") }
            isTired = true
            return
        }
        isTired = false
        try? recent.map { "\($0)\n" }.joined().write(to: restarts, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, Bundle.main.bundlePath, url.path, restarts.path]
        process.standardInput = Pipe()
        do { try process.run() } catch { return Log.hiddenScreen.error("сторож убранных окон не запущен: \(error.localizedDescription, privacy: .public)") }
        watcher = process
    }

    /// `build.sh --install` узнаёт сторожа по имени файла и снимает его до замены программы.
    static let script = "read -r _; sleep 1; [ -e \"$1\" ] && date +%s >> \"$2\" && exec /usr/bin/open -g \"$0\""
}

/// Окна, убранные с экрана мини-окном Dock: стоят за углом экрана, видна полоска в 1 pt. Поэтому macOS и сама программа считают
/// их видимыми, и картинка живая. Экран не мигает, мониторы не сдвигаются. Не ставится за угол — есть запасной дисплей.
/// Mac Utils упала — сторож запускает её снова, и она возвращает окна по файлу.
@MainActor
public final class WindowParking {
    public static let shared = WindowParking()

    public enum Failure: Error, Equatable { case noAccess, notHere, notMoved }

    private struct Parked {
        var window: ParkedWindow
        /// Куда ставили в последний раз. Встать окно могло чуть иначе: заголовок и панель кнопок macOS держит на экране целиком.
        var spot: CGPoint?
        /// Человек уже ушёл из этого окна: следующий переход в него — просьба вернуть.
        var isLeft = false
        /// Просили вернуть, но сейчас нельзя (звонок) или нечем (окна нет на экране): вернём, как только станет можно.
        var wantsBack = false
        /// С какого времени окна нет на экране и когда его последний раз пробовали вернуть.
        var awaySince: TimeInterval?
        var triedAt: TimeInterval?
        /// Из файла: окно могло уже встать на место без нас.
        var isRecovered = false
        /// Столько проверок подряд окно стоит не там, куда его убрали.
        var misses = 0
    }

    private enum Back { case done, gone, away, failed }

    /// Состав изменился: окно вернулось само или пропало.
    public var onChange: () -> Void = {}
    private let system: ParkingSystem
    private var parked: [CGWindowID: Parked] = [:]
    private var timer: Timer?
    private var layout: [CGRect] = []
    private var layoutMisses = 0
    private let display: ParkingDisplay
    /// Запасной дисплей появился или пропал: столько проверок мониторы ещё могут вставать на места.
    private var relayout = 0
    /// Убираем прямо сейчас (дисплей появляется не сразу).
    private var parking: Set<CGWindowID> = []

    init(system: ParkingSystem? = nil) {
        self.system = system ?? ParkingSystem()
        display = ParkingDisplay(system: self.system)
        display.onLost = { [weak self] in self?.displayLost() }
    }

    /// Убранные окна и места, где они стояли (координаты CG).
    public var homes: [CGWindowID: CGRect] { parked.mapValues(\.window.home) }
    /// Окно остаётся убранным: его программу прячет включённый «Скрытый экран».
    public func isHeld(_ id: CGWindowID) -> Bool { parked[id].map { system.isSecret($0.window.bundleID) } ?? false }

    // MARK: Убрать и вернуть

    public func park(_ id: CGWindowID, pid: pid_t) async -> Failure? {
        guard parked[id] == nil, !parking.contains(id) else { return nil }
        parking.insert(id)
        defer { parking.remove(id) }
        guard system.canMove() else { return .noAccess }
        guard let window = visible(id, pid) else { return .notHere }
        if !tuckAway(window) {
            Log.hiddenScreen.info("окно \(id) за угол экрана не ставится: беру запасной дисплей")
            guard await display.open(for: window.frame) else { return .notMoved }
            settleLayout()
            // Пока дисплей появлялся, окно могли закрыть или свернуть. Рамку отсюда не берём: macOS ещё может отдавать место за краем
            // после пробы, и оно записалось бы как место, куда вернуть окно.
            guard visible(id, pid) != nil else { return .notHere }
            guard putOnDisplay(window) else { return .notMoved }
        }
        Log.hiddenScreen.info("окно \(id) убрано с экрана, всего \(self.parked.count)")
        giveFocusAway(from: pid)
        onChange()
        return nil
    }

    /// Свёрнутое, на другом рабочем столе, спрятанное: программа его сейчас не рисует, и двигать его нечем.
    /// Окно с дисплея «Скрытого экрана» не трогаем: его старого места на настоящем мониторе нет.
    /// Полноэкранное занимает свой рабочий стол целиком: с него его не унести.
    private func visible(_ id: CGWindowID, _ pid: pid_t) -> HiddenWindowInfo? {
        system.windows().first { $0.id == id && $0.pid == pid && !system.isSecret($0.bundleID) && !system.physical().contains($0.frame) }
    }

    /// За угол, а не пускает программа вниз — за край экрана. false — окно на прежнем месте.
    private func tuckAway(_ window: HiddenWindowInfo) -> Bool {
        let physical = system.physical()
        let places = [spot(for: window, home: window.frame, physical: physical), ParkingRules.edges(for: window.frame, physical: physical).first].compactMap { $0 }
        guard !places.isEmpty else { return false }
        if parked.isEmpty { (layout, layoutMisses) = (physical, 0) }
        record(window, spot: places[0])
        for place in places {
            parked[window.id]?.spot = place
            let now = system.tuck(window, place)
            // Торчит больше полоски — не убрано.
            if let now, ParkingRules.isTucked(now, physical: physical), settled(window.id, { ParkingRules.isTucked($0, physical: physical) }) { return true }
            Log.hiddenScreen.info("окно \(window.id) \(WindowMover.text(window.frame), privacy: .public) не встало в \(Int(place.x)),\(Int(place.y)): \(now.map(WindowMover.text) ?? "AX не отвечает", privacy: .public)")
        }
        putBack(window)
        return false
    }

    private func putOnDisplay(_ window: HiddenWindowInfo) -> Bool {
        let hidden = display.frame
        record(window, isOnDisplay: true)
        if system.move(window, ParkingRules.place(window.frame, in: hidden, physical: system.physical()), window.frame.size),
           settled(window.id, { $0.intersects(hidden) }) { return true }
        Log.hiddenScreen.error("окно \(window.id) не встало и на запасной дисплей")
        putBack(window)
        return false
    }

    /// Сначала запись, потом перенос: упадём между ними — окно всё равно вернётся.
    private func record(_ window: HiddenWindowInfo, spot: CGPoint? = nil, isOnDisplay: Bool? = nil) {
        parked[window.id] = Parked(window: ParkedWindow(id: window.id, pid: window.pid, bundleID: window.bundleID, home: window.frame, isOnDisplay: isOnDisplay), spot: spot)
        changed()
    }

    private func putBack(_ window: HiddenWindowInfo) {
        _ = system.move(window, window.frame.origin, window.frame.size)
        parked[window.id] = nil
        changed()
    }

    /// Встало ли окно по данным macOS. Они приходят позже ответа программы.
    private func settled(_ id: CGWindowID, _ isRight: (CGRect) -> Bool) -> Bool {
        for _ in 0..<ParkingRules.settleTries {
            guard let frame = system.find(id)?.frame else { return false }
            if isRight(frame) { return true }
            system.pause()
        }
        return false
    }

    /// Мониторы сейчас двигали мы сами: это не смена набора.
    private func settleLayout() {
        (layout, layoutMisses, relayout) = (system.physical(), 0, ParkingRules.changedChecks)
        watch(needsWatch)
    }

    /// Запасной дисплей пропал, и macOS выложила окна на экран: ставим точно на место. Тайные уже спрятаны и ждут конца звонка.
    private func displayLost() {
        settleLayout()
        for (id, item) in parked where item.window.isOnDisplay == true { unpark(id) }
    }

    /// Вернуть на место. false — ещё не вернулось: сейчас нельзя, окна нет на экране или программа его не отдаёт. Попробуем снова сами.
    @discardableResult
    public func unpark(_ id: CGWindowID) -> Bool {
        guard let item = parked[id], !item.wantsBack else { return false }
        guard !system.isSecret(item.window.bundleID) else {
            parked[id]?.wantsBack = true
            Log.hiddenScreen.info("окно \(id) остаётся убранным: включён «Скрытый экран»")
            return false
        }
        return giveBack(id, item)
    }

    private func giveBack(_ id: CGWindowID, _ item: Parked) -> Bool {
        switch bringBack(item.window) {
        case .done, .gone:
            forget(id)
            return true
        case .away, .failed:
            if !item.wantsBack { Log.hiddenScreen.info("окно \(id) пока не вернулось, пробуем дальше") }
            parked[id]?.wantsBack = true
            return false
        }
    }

    private func bringBack(_ item: ParkedWindow) -> Back {
        let seen = system.windows().first { $0.id == item.id && $0.pid == item.pid }
        // Свёрнутое и спрятанное тоже двигаем: развернётся оно уже на своём месте.
        guard let window = seen ?? system.find(item.id), window.pid == item.pid else { return .gone }
        guard let origin = ParkingRules.home(item.home, physical: system.physical()) else { return .failed }
        let isBack = system.move(window, origin, item.home.size)
        if isBack { Log.hiddenScreen.info("окно \(item.id) возвращено") }
        return isBack ? .done : seen == nil ? .away : .failed
    }

    /// Выход: окна на место. Тайные отдаём «Скрытому экрану» — он сам решает, когда их показать. Но вернёт он не всякое (ещё
    /// запускался, окно было свёрнуто), поэтому они, как и невернувшиеся, остаются в файле до следующего запуска.
    public func shutdown() {
        defer { display.close("выключение") }  // l10n: data — причина для журнала
        guard !parked.isEmpty else { return watch(false) }
        system.guardWindows(false)
        var left: [ParkedWindow] = []
        for var item in parked.values.map(\.window) {
            if system.isSecret(item.bundleID) {
                system.handOver(item.id, item.home)
                item.isOnDisplay = nil
                left.append(item)
            } else if [.away, .failed].contains(bringBack(item)) { left.append(item) }
        }
        parked = [:]
        timer?.invalidate()
        timer = nil
        system.save(left.sorted { $0.id < $1.id })
        onChange()
    }

    /// После падения: окна из файла — на место.
    public func recover() {
        for item in system.load() where parked[item.id] == nil { parked[item.id] = Parked(window: item, wantsBack: true, isRecovered: true) }
        guard !parked.isEmpty else { return }
        layout = system.physical()
        changed()
        check()
    }

    private func forget(_ id: CGWindowID) {
        parked[id] = nil
        changed()
        onChange()
    }

    private func changed() {
        system.save(parked.values.map(\.window).sorted { $0.id < $1.id })
        system.guardWindows(!parked.isEmpty)
        watch(needsWatch)
    }

    private var needsWatch: Bool { !parked.isEmpty || display.isOpen }

    /// Убрали окно, с которым работали: клавиши не должны уходить в невидимое.
    private func giveFocusAway(from pid: pid_t) {
        guard system.front() == pid else { return }
        let next = system.windows().first { $0.layer == 0 && parked[$0.id] == nil && $0.pid != pid && !display.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        if let next = next?.pid ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier { system.activate(next) }
    }

    /// Первое место, где полоску ничто не закрывает; всё закрыто — просто первое.
    private func spot(for window: HiddenWindowInfo, home: CGRect, physical: [CGRect]) -> CGPoint? {
        let size = window.frame.size, spots = ParkingRules.spots(for: CGRect(origin: home.origin, size: size), physical: physical)
        // Другие убранные — тоже помеха, где бы они ни были в порядке окон: порядок меняется.
        let list = system.windows(), others = list.filter { $0.id != window.id && $0.layer == 0 && $0.alpha >= 1 }.map(\.frame)
        return spots.first { !ParkingRules.isCovered(CGRect(origin: $0, size: size), by: others, physical: physical) } ?? spots.first
    }

    // MARK: Присмотр

    private func watch(_ isOn: Bool) {
        guard isOn != (timer != nil), system.usesTimer else { return }
        timer?.invalidate()
        timer = nil
        guard isOn else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Раз в секунду, пока есть убранные окна или запасной дисплей.
    func check() {
        // За экраном блокировки окна и мониторы ведут себя иначе: разберёмся после.
        guard needsWatch, !system.isLocked() else { return }
        let physical = system.physical()
        if relayout > 0 {
            relayout -= 1
            (layout, layoutMisses) = (physical, 0)
            return
        }
        layoutMisses = Set(physical.map(\.debugDescription)) == Set(layout.map(\.debugDescription)) ? 0 : layoutMisses + 1
        if layoutMisses >= ParkingRules.changedChecks {
            // Углы уже другие, прятать дальше ненадёжно. Тайные вернутся после звонка.
            Log.hiddenScreen.info("мониторы изменились: возвращаю убранные окна")
            (layout, layoutMisses) = (physical, 0)
            for id in parked.keys { unpark(id) }
        }
        // Мониторы перестраиваются: рамки сейчас ни о чём не говорят.
        guard layoutMisses == 0 else { return }
        let windows = system.windows(), now = system.now(), mine = Set(parked.keys)
        for (id, item) in parked { look(id, item, windows, physical, now) }
        // Только что возвращённое в этом списке ещё на старом месте: оно не чужое.
        if display.check(windows, mine: mine.union(parking), needed: !parking.isEmpty || parked.values.contains { $0.window.isOnDisplay == true }) { settleLayout() }
        guard let front = system.front(), parked.values.contains(where: { $0.window.pid == front }) else {
            for id in parked.keys { parked[id]?.isLeft = true }
            return
        }
        let focused = system.focused(front)
        for (id, item) in parked {
            if item.window.pid != front || focused != id { parked[id]?.isLeft = true } else if item.isLeft { unpark(id) }
        }
    }

    private func look(_ id: CGWindowID, _ item: Parked, _ windows: [HiddenWindowInfo], _ physical: [CGRect], _ now: TimeInterval) {
        let index = windows.firstIndex { $0.id == id && $0.pid == item.window.pid }, isSecret = system.isSecret(item.window.bundleID)
        guard let window = index.map({ windows[$0] }) ?? system.find(id), window.pid == item.window.pid else { return forget(id) }
        // После прошлого запуска окно уже стоит там, где его видно: «Скрытый экран», macOS или человек поставили его сами.
        if item.isRecovered, item.window.isOnDisplay != true, !isSecret, !ParkingRules.isTucked(window.frame, physical: physical) { return forget(id) }
        guard let index else {
            // Свёрнуто, спрятано или на другом рабочем столе: место помним. Просили вернуть — двигаем и невидимое.
            let since = item.awaySince ?? now
            parked[id]?.awaySince = since
            guard item.wantsBack, !isSecret, now - since < ParkingRules.awayLimit || now - (item.triedAt ?? since) >= ParkingRules.awayPause else { return }
            parked[id]?.triedAt = now
            _ = giveBack(id, item)
            return
        }
        parked[id]?.awaySince = nil
        // Сейчас окном распоряжается «Скрытый экран».
        if isSecret { return }
        if item.wantsBack { _ = giveBack(id, item); return }
        guard ParkingRules.isTucked(window.frame, physical: physical) else {
            // Человек или программа вернули окно сами. Не с первого раза: «Скрытый экран» мог ещё не закончить возврат.
            parked[id]?.misses += 1
            if item.misses + 1 >= ParkingRules.changedChecks { forget(id) }
            return
        }
        parked[id]?.misses = 0
        if item.window.isOnDisplay == true { return }
        // Полоску закрыли — переставляем туда, где её видно. Некуда — оставляем.
        let front = windows[..<index].filter { $0.layer == 0 && $0.alpha >= 1 }.map(\.frame)
        guard ParkingRules.isCovered(window.frame, by: front, physical: physical), let next = spot(for: window, home: item.window.home, physical: physical),
              next != item.spot else { return }
        let others = windows.filter { $0.id != id && $0.layer == 0 && $0.alpha >= 1 }.map(\.frame)
        guard !ParkingRules.isCovered(CGRect(origin: next, size: window.frame.size), by: others, physical: physical) else { return }
        parked[id]?.spot = next
        // Там не вышло — обратно: и закрытая полоска лучше окна на виду.
        if let now = system.tuck(window, next), !ParkingRules.isTucked(now, physical: physical) { _ = system.tuck(window, window.frame.origin) }
    }
}
