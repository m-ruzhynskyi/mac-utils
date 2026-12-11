import AppKit
import MUCore

/// Окно Moonlight: оконный режим или на весь экран (полноэкранный или без рамки — по рамке их не различить).
package enum MoonlightWindowMode: Equatable, Sendable {
    case none
    case windowed
    case fullScreen

    package var title: String {
        switch self {
        case .none: return "окна нет"
        case .windowed: return "в окне"
        case .fullScreen: return "на весь экран"
        }
    }

    /// Одно окно процесса Moonlight (любой слой, в том числе не на текущем экране).
    package struct Window: Equatable, Sendable {
        package var layer: Int
        package var frame: CGRect

        package init(layer: Int, frame: CGRect) {
            self.layer = layer
            self.frame = frame
        }
    }

    /// Режим по окнам процесса. Полноэкранный стрим живёт в своём Space и часто не на слое 0 (SDL поднимает окно выше),
    /// поэтому смотрим все окна pid на любом слое. Окно ≈ дисплей — «на весь экран». Moonlight впереди, а окна не
    /// нашлось (28.11: 251 раз «окна нет» в полноэкранном режиме) — тоже «на весь экран».
    package static func of(frontmost: Bool, windows: [Window], screens: [CGRect]) -> MoonlightWindowMode {
        let real = windows.filter { $0.frame.width >= 100 && $0.frame.height >= 100 }
        let full = real.contains { window in
            screens.contains { screen in
                abs(screen.minX - window.frame.minX) <= 2 && abs(screen.minY - window.frame.minY) <= 2
                    && abs(screen.width - window.frame.width) <= 2 && abs(screen.height - window.frame.height) <= 2
            }
        }
        if full { return .fullScreen }
        if real.isEmpty { return frontmost ? .fullScreen : .none }
        // Экран с вырезом: полноэкранное окно ниже выреза, на 32–38 pt ниже рамки дисплея. Впереди и накрывает ≥ 95 %
        // дисплея — тоже «на весь экран». Окно, распахнутое почти на весь экран (без строки меню, ~97 %), тоже попадёт сюда:
        // это только сведение для журнала, на замены режим окна не влияет.
        if frontmost, real.contains(where: { window in screens.contains { coverage(window.frame, of: $0) >= 0.95 } }) { return .fullScreen }
        return .windowed
    }

    /// Какую долю площади дисплея накрывает окно.
    package static func coverage(_ window: CGRect, of screen: CGRect) -> Double {
        let area = screen.width * screen.height
        guard area > 0 else { return 0 }
        let overlap = window.intersection(screen)
        return overlap.isNull ? 0 : Double(overlap.width * overlap.height / area)
    }

    /// Для журнала: сколько окон у pid и их слои (без заголовков).
    package static func summary(_ windows: [Window]) -> String {
        windows.isEmpty ? "окон 0" : "окон \(windows.count), слои \(windows.map { String($0.layer) }.joined(separator: ","))"
    }
}

/// Решение «Moonlight впереди» — по передней программе: bundle id и pid живого процесса Moonlight. Окно — только
/// дополнительное сведение (в полноэкранном Space его может не быть в списке окон).
package enum MoonlightFront: Equatable, Sendable {
    case front(pid_t)
    case runningNotFront
    case notRunning

    package var title: String {
        switch self {
        case let .front(pid): return "впереди (pid \(pid))"
        case .runningNotFront: return "запущен, не впереди"
        case .notRunning: return "не запущен"
        }
    }

    package var pid: pid_t? {
        if case let .front(pid) = self { return pid }
        return nil
    }

    /// `frontBundle`/`frontPID` — передняя программа; `running` — pid запущенных процессов с bundle id `target`.
    /// Впереди — только если bundle совпал и этот pid среди живых (перезапущенный Moonlight с новым pid — тоже впереди).
    package static func decide(frontBundle: String?, frontPID: pid_t?, running: [pid_t], target: String) -> MoonlightFront {
        if frontBundle == target, let frontPID, running.contains(frontPID) { return .front(frontPID) }
        return running.isEmpty ? .notRunning : .runningNotFront
    }
}

/// Передняя программа с кэшем по `didActivateApplicationNotification` (не спрашивать систему на каждое нажатие).
@MainActor
package final class MoonlightFrontDetector {
    package static let shared = MoonlightFrontDetector()
    /// Чью программу считать «Moonlight» (отладка `--moonlight-keys-target` — только в самопроверке и детекторе).
    package var target = MoonlightKeys.bundleID
    private var frontBundle: String?
    private var frontPID: pid_t?
    private var token: NSObjectProtocol?

    private init() {
        refresh()
        isTargetRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: target).filter { !$0.isTerminated }.isEmpty
        watchLifecycle()
        token = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                  object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                self?.frontBundle = app?.bundleIdentifier
                self?.frontPID = app?.processIdentifier
            }
        }
    }

    /// Перечитать переднюю программу у системы (при старте и в детекторе).
    package func refresh() {
        let app = NSWorkspace.shared.frontmostApplication
        frontBundle = app?.bundleIdentifier
        frontPID = app?.processIdentifier
        refreshRunning()
    }

    package var front: (bundle: String?, pid: pid_t?) { (frontBundle, frontPID) }

    /// Решение на каждое нажатие: сначала дешёвое сравнение закэшированного bundle id; список процессов — только когда
    /// впереди программа с нужным bundle id (ревью #231, п. 1б).
    package var state: MoonlightFront {
        guard frontBundle == target else { return isTargetRunning ? .runningNotFront : .notRunning }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: target).filter { !$0.isTerminated }.map(\.processIdentifier)
        return MoonlightFront.decide(frontBundle: frontBundle, frontPID: frontPID, running: running, target: target)
    }

    /// Запущен ли Moonlight — по уведомлениям о запуске и выходе программ (не на каждое нажатие).
    package private(set) var isTargetRunning = false
    private var lifecycle: [NSObjectProtocol] = []
    /// Moonlight запустился или вышел — для сервиса: перехват только пока Moonlight запущен.
    package var onTargetRunningChanged: ((Bool) -> Void)?

    private func refreshRunning() {
        let now = !NSRunningApplication.runningApplications(withBundleIdentifier: target).filter { !$0.isTerminated }.isEmpty
        guard now != isTargetRunning else { return }
        isTargetRunning = now
        onTargetRunningChanged?(now)
    }

    private func watchLifecycle() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            lifecycle.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let bundle = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                MainActor.assumeIsolated {
                    guard let self, bundle == self.target else { return }
                    self.refreshRunning()
                    // В момент didTerminate система может ещё отдавать уходящий процесс — перечитать через 0,5 с.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                        MainActor.assumeIsolated { self?.refreshRunning() }
                    }
                }
            })
        }
    }

    /// pid Moonlight, если он впереди.
}

/// Куда отправлять свои события (замены с придержанной ⌘ и «Win+L в стрим»).
package enum MoonlightPostRoute: String, Sendable, CaseIterable {
    /// В очередь процесса Moonlight (`postToPid`), мимо tap.
    case pid
    /// Как с клавиатуры, на уровне HID: проходит все tap, в том числе Moonlight.
    case hid
    /// На уровне сеанса.
    case session

    package var title: String {
        switch self {
        case .pid: return "в процесс Moonlight"
        case .hid: return "как с клавиатуры (HID)"
        case .session: return "на уровне сеанса"
        }
    }
}

/// Системная часть: Moonlight впереди, его окно, отправка событий. Только чтение, кроме отправки своих событий.
@MainActor
package enum MoonlightSystem {
    /// pid Moonlight, если он впереди (детектор по передней программе).
    package static var frontPID: pid_t? { MoonlightFrontDetector.shared.state.pid }

    package static var running: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: MoonlightFrontDetector.shared.target).first
    }

    /// Все окна процесса на любом слое, не только на текущем экране (полноэкранный Space).
    package static func windows(pid: pid_t) -> [MoonlightWindowMode.Window] {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid, let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return MoonlightWindowMode.Window(layer: info[kCGWindowLayer as String] as? Int ?? 0, frame: frame)
        }
    }

    package static func screens() -> [CGRect] {
        let primary = NSScreen.screens.first?.frame.height ?? 0
        return NSScreen.screens.map { CGRect(x: $0.frame.minX, y: primary - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
    }

    /// Режим окна и сведения для журнала («окон 2, слои 0,25»).
    package static func windowInfo(pid: pid_t, frontmost: Bool) -> (mode: MoonlightWindowMode, summary: String) {
        let list = windows(pid: pid)
        return (MoonlightWindowMode.of(frontmost: frontmost, windows: list, screens: screens()), MoonlightWindowMode.summary(list))
    }

    package static func windowMode(pid: pid_t) -> MoonlightWindowMode {
        windowInfo(pid: pid, frontmost: frontPID == pid).mode
    }

    /// «Захват системных сочетаний» в настройках Moonlight (`capturesyskeys`, только этот ключ). nil — не задан.
    package static func capturesSystemKeys() -> Bool? {
        (CFPreferencesCopyAppValue("capturesyskeys" as CFString, MoonlightKeys.bundleID as CFString) as? NSNumber)?.boolValue
    }

    /// Событие клавиатуры с пометкой Mac Utils (свой tap его пропускает).
    package static func event(_ stroke: KeyStroke, source: CGEventSource?) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(truncatingIfNeeded: stroke.keyCode),
                                  keyDown: stroke.kind != .up) else { return nil }
        if stroke.kind == .flags { event.type = .flagsChanged }
        event.flags = CGEventFlags(rawValue: stroke.flags)
        event.setIntegerValueField(.eventSourceUserData, value: MoonlightKeys.marker)
        return event
    }

    package static func post(_ strokes: [KeyStroke], route: MoonlightPostRoute, pid: pid_t?) {
        let source = CGEventSource(stateID: .privateState)
        for stroke in strokes {
            guard let event = event(stroke, source: source) else { continue }
            switch route {
            case .pid:
                if let pid { event.postToPid(pid) }
            case .hid:
                event.post(tap: .cghidEventTap)
            case .session:
                event.post(tap: .cgSessionEventTap)
            }
        }
    }
}

/// Перехват клавиш на выбранном уровне: решение — `MoonlightKeysMachine`, здесь только применение.
@MainActor
package final class MoonlightKeysTap {
    package enum Level: String, Sendable, CaseIterable { case session, hid }

    package let level: Level
    package var route: MoonlightPostRoute
    package var machine: MoonlightKeysMachine
    /// Каждое событие при Moonlight впереди: что пришло и что сделали (для прототипа).
    package var onEvent: ((KeyStroke, MoonlightKeyAction) -> Void)?
    /// Текущие горячие клавиши Mac Utils (из настроек приложения) — читаются при каждом нажатии с Moonlight впереди.
    package var reservedKeys: () -> [MoonlightReservedKey] = { [] }
    /// Своя горячая клавиша поймана tap (`ReservedHandling.capture`) — выполнить действие.
    package var onHotKey: ((UInt32) -> Void)?
    /// ⌘Tab пойман tap — переключатель программ Mac.
    package var onMac: ((MoonlightMacAction) -> Void)?
    /// Открыт переключатель программ Mac (после ⌘Tab): все клавиши — ему как есть (Tab, ⇧Tab, Esc, отпускание ⌘),
    /// без замен; состояние нажатий забывается — ⌘ отпустят уже в переключателе.
    package var bypass: () -> Bool = { false }
    /// Предохранитель сработал — перехват снят (петля своих событий).
    package var onLoop: (() -> Void)?
    package private(set) var loopTripped = false
    /// Moonlight впереди (его pid) и отправка своих событий — подменяются в тестах (без системы и без отправки).
    package var frontPID: @MainActor () -> pid_t? = { MoonlightSystem.frontPID }
    package var post: @MainActor ([KeyStroke], MoonlightPostRoute, pid_t?) -> Void = { MoonlightSystem.post($0, route: $1, pid: $2) }
    /// Отправка копии события мыши (после придержанных модификаторов) — на уровне HID; подменяется в тестах.
    package var postEvent: @MainActor (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }
    /// Часы (системное время работы) — подменяются в тестах.
    package var now: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Свои события, отправленные туда, откуда они снова пройдут через этот перехват (HID; сеанс — при перехвате сеанса),
    /// и ещё не вернувшиеся: время отправки каждого. Пока список не пуст, настоящее событие, пришедшее к перехвату, стояло
    /// в очереди раньше них — пропустить его сейчас значит обогнать их: отпускание ⇧ раньше нажатия, ⇧ и буква залипают
    /// на ПК, Sunshine повторяет букву (04.12, «зажимает шифт… печатает очень много»). Такое событие поглощается и уходит
    /// своей копией через HID — в конец той же очереди, после них.
    private var inFlight: [TimeInterval] = []
    /// Своё событие не вернулось за это время (отправка не удалась, перехват снимали) — больше его не ждём. Срок один —
    /// от первой из ещё не вернувшихся своих отправок: копии и новые замены его не продлевают (ревью #259, п. 1).
    package static let inFlightLimit: TimeInterval = 1
    package var eventsInFlight: Int { inFlight.count }
    /// Свои события не вернулись в срок — путь их не возвращает (или теряет). Тогда порядок не держим (как до правки):
    /// иначе каждое настоящее событие ждало бы того, что не придёт, и ввод глотался бы. Снова держим, когда своё
    /// помеченное событие вернётся.
    package private(set) var ownEventsLost = false
    /// Предохранитель копий сработал и это уже записано в журнал (одна запись на срабатывание, ревью #259, п. 3).
    private var copyFuseLogged = false
    /// Предохранитель копий: если своя копия вернулась непохожей на свою (пометка и pid не дошли), она снова ушла бы
    /// копией — петля. Больше `LoopFuse.limit` копий в секунду — перестаём ждать свои события, пропускаем как есть.
    private var copyFuse = LoopFuse()
    private var fuse = LoopFuse()
    private var tap: EventTap?
    private var holdTimer: DispatchWorkItem?

    package init(level: Level, route: MoonlightPostRoute = .pid, machine: MoonlightKeysMachine = MoonlightKeysMachine()) {
        self.level = level
        self.route = route
        self.machine = machine
    }

    /// Второй перехват на уровне сеанса — только горячие клавиши Mac Utils и ⌘Tab (`onlyHotKeys`), когда замена на HID:
    /// Logi Options+ вбрасывает свои сочетания (кнопка мыши → ⇧⌘X) в сеанс, и перехват HID их не видит (журнал 321925a).
    /// nil — замена и так на уровне сеанса.
    package static func sessionHotKeys(for main: MoonlightKeysTap) -> MoonlightKeysTap? {
        guard main.level == .hid else { return nil }
        var machine = MoonlightKeysMachine(enabled: main.machine.enabled, commandMode: main.machine.commandMode)
        machine.table = main.machine.table
        machine.reservedHandling = main.machine.reservedHandling
        machine.onlyHotKeys = true
        let tap = MoonlightKeysTap(level: .session, route: main.route, machine: machine)
        tap.reservedKeys = main.reservedKeys
        tap.onHotKey = main.onHotKey
        tap.onMac = main.onMac
        tap.bypass = main.bypass
        tap.onLoop = main.onLoop
        tap.frontPID = main.frontPID
        tap.post = main.post
        tap.postEvent = main.postEvent
        return tap
    }

    @discardableResult
    package func start() -> Bool {
        guard !loopTripped else { return false }
        // Кнопки мыши и прокрутка — только чтобы отпустить придержанные модификаторы раньше (⇧-щелчок, ⌃-прокрутка на ПК).
        let mouse: [CGEventType] = machine.onlyHotKeys ? []
            : [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .leftMouseUp, .rightMouseUp, .otherMouseUp]
        let tap = tap ?? EventTap(types: [.keyDown, .keyUp, .flagsChanged] + mouse, location: level == .hid ? .cghidEventTap : .cgSessionEventTap) {
            [weak self] type, event in self?.handle(type: type, event: event) ?? true
        }
        tap.onDisabled = { [weak tap, weak self] in
            guard let self else { return }
            let reason = tap?.lastDisableType == .tapDisabledByUserInput ? "пользователем или системой" : "по тайм-ауту (главный поток занят)"
            let released = self.releaseKeys()
            Log.moonlight.notice("клавиши Moonlight: перехват \(self.level.rawValue, privacy: .public) отключён \(reason, privacy: .public) и включён снова; отпущено замен: \(released, privacy: .public)")
            self.inFlight.removeAll()
            self.ownEventsLost = false
        }
        self.tap = tap
        return tap.start()
    }

    package func stop() {
        if tap != nil { releaseKeys() }
        tap?.stop()
        tap = nil
        holdTimer?.cancel()
        holdTimer = nil
        inFlight.removeAll()
        ownEventsLost = false
    }

    /// Вернётся ли событие, отправленное этим путём, через этот перехват (и, значит, встанет в ту же очередь).
    private func returnsHere(_ route: MoonlightPostRoute) -> Bool {
        switch route {
        case .hid: return true
        case .session: return level == .session
        case .pid: return false
        }
    }

    /// Отправить свои события и запомнить те, что пройдут через этот перехват.
    private func send(_ strokes: [KeyStroke], route: MoonlightPostRoute, pid: pid_t?) {
        guard !strokes.isEmpty else { return }
        post(strokes, route, pid)
        if returnsHere(route) { inFlight += Array(repeating: inFlight.first ?? now(), count: strokes.count) }
    }

    /// Копия события (мыши или клавиатуры, уже изменённого) — своим событием через HID, в конец очереди.
    private func sendCopy(_ event: CGEvent) -> Bool {
        guard let copy = event.copy() else { return true }
        copy.setIntegerValueField(.eventSourceUserData, value: MoonlightKeys.marker)
        // Второй признак своего (`MoonlightKeys.isOwn`): у копии настоящего события отправитель был бы чужой.
        copy.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
        postEvent(copy)
        inFlight.append(inFlight.first ?? now())
        return false
    }

    /// Настоящее событие, которое надо пропустить: свои ещё в пути — его копия встаёт за ними; иначе — как есть.
    private func deliver(_ event: CGEvent, behind: Bool) -> Bool {
        guard behind else { return true }
        if copyFuse.record(at: now()) {
            inFlight.removeAll()
            if !copyFuseLogged {
                copyFuseLogged = true
                Log.moonlight.error("клавиши Moonlight: копии событий по кругу — порядок больше не держим, события как есть")
            }
            return true
        }
        copyFuseLogged = false
        return sendCopy(event)
    }

    /// Решение по одному событию: true — пропустить (возможно, изменённым), false — поглотить. Для тестов — с подменой
    /// `frontPID` и `post` (настоящий перехват не ставится).
    package func handle(type: CGEventType, event: CGEvent) -> Bool {
        let synthetic = MoonlightKeys.isOwn(userData: event.getIntegerValueField(.eventSourceUserData),
                                            sourcePID: event.getIntegerValueField(.eventSourceUnixProcessID))
        // Своё вернулось — одним в пути меньше (очередь одна, порядок сохраняется — считать хватает). Настоящее: свои,
        // что ещё в пути, стоят в очереди за ним — пропускать его нельзя, только копией следом (`deliver`).
        // Считаются только помеченные свои: события других частей Mac Utils (HiddenScreen) свои лишь по pid — они
        // идут как есть, но счёт не трогают (ревью #259, п. 4).
        if synthetic {
            if event.getIntegerValueField(.eventSourceUserData) == MoonlightKeys.marker {
                if !inFlight.isEmpty { inFlight.removeFirst() }
                if ownEventsLost {
                    ownEventsLost = false
                    Log.moonlight.info("клавиши Moonlight: свои события снова возвращаются — порядок держим")
                }
            }
        } else {
            let t = now(), before = inFlight.count
            inFlight.removeAll { t - $0 > Self.inFlightLimit }
            if inFlight.count < before, !ownEventsLost {
                ownEventsLost = true
                Log.moonlight.error("клавиши Moonlight: свои события не вернулись за \(Self.inFlightLimit, privacy: .public) с — порядок не держим, события как есть")
            }
        }
        let behind = !synthetic && !inFlight.isEmpty && !ownEventsLost
        let kind: KeyStroke.Kind
        switch type {
        case .keyDown: kind = .down
        case .keyUp: kind = .up
        case .flagsChanged: kind = .flags
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            return synthetic ? true : mouse(event, behind: behind)
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            // Отпускание кнопки не должно обогнать свою копию нажатия (⇧-щелчок) — иначе кнопка залипает на ПК.
            return deliver(event, behind: behind)
        default: return true
        }
        let isRepeat = kind == .down && event.getIntegerValueField(.keyboardEventAutorepeat) == 1
        let stroke = KeyStroke(kind, event.getIntegerValueField(.keyboardEventKeycode), event.flags.rawValue, isRepeat: isRepeat)
        let front = frontPID()
        if !synthetic, kind != .flags, let line = lag.record(Self.lag(of: event), at: now()) {
            Log.moonlight.notice("клавиши Moonlight: \(line, privacy: .public)")
        }
        if front != nil, !synthetic, bypass() {
            releaseKeys()
            return deliver(event, behind: behind)
        }
        // Горячие клавиши — и на модификаторах: по ним решается, придержать ли модификатор.
        if front != nil, kind != .up { machine.reserved = reservedKeys() }
        let action = machine.process(stroke, front: front != nil, synthetic: synthetic)
        if front != nil, !synthetic { onEvent?(stroke, action) }
        // Придержанные модификаторы, которые не достались горячей клавише, машина уже вложила в `.replace` перед событием.
        scheduleHoldRelease()
        switch action {
        case .pass:
            return deliver(event, behind: behind)
        case let .modify(out):
            if out.keyCode != stroke.keyCode { event.setIntegerValueField(.keyboardEventKeycode, value: out.keyCode) }
            event.flags = CGEventFlags(rawValue: out.flags)
            // Изменённое событие — своё (режим Ctrl `flags`): второй перехват не примет ⌃+клавишу замены за горячую клавишу.
            event.setIntegerValueField(.eventSourceUserData, value: MoonlightKeys.marker)
            return deliver(event, behind: behind)
        case let .replace(strokes):
            let autorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) == 1
            if !strokes.isEmpty, fuse.record(at: ProcessInfo.processInfo.systemUptime, autorepeat: autorepeat) {
                // Свои события вернулись к нам как настоящие и порождают новые: снять перехват, ничего не слать.
                loopTripped = true
                stop()
                machine.reset()
                Log.moonlight.error("клавиши Moonlight: петля, перехват выключен (больше \(LoopFuse.limit) своих последовательностей за \(Int(LoopFuse.window)) с)")
                onLoop?()
                return true
            }
            send(strokes, route: route, pid: front)
            return false
        case let .hotKey(id):
            onHotKey?(id)
            return false
        case let .mac(action):
            onMac?(action)
            return false
        }
    }

    /// Сбросить состояние нажатий, сначала отпустив на ПК то, что там нажато заменой (⌘C → Ctrl+C): перехват отключали,
    /// открыт переключатель программ Mac, перехват снимают. Возвращает число отправленных событий.
    @discardableResult
    package func releaseKeys() -> Int {
        let strokes = machine.releaseAll()
        holdTimer?.cancel()
        holdTimer = nil
        guard !strokes.isEmpty, let pid = frontPID() else { return 0 }
        send(strokes, route: route, pid: pid)
        return strokes.count
    }

    /// Опоздание событий к перехвату (главный поток Mac Utils занят): опоздавшее отпускание буквы — повтор буквы на ПК.
    private var lag = MoonlightKeysLag()

    /// Сколько событие шло до перехвата, с; nil — метки времени нет (своё, созданное в тестах).
    private static func lag(of event: CGEvent) -> TimeInterval? {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return MoonlightKeysLag.lag(timestamp: event.timestamp, machNow: mach_absolute_time(),
                                    nanosNow: clock_gettime_nsec_np(CLOCK_UPTIME_RAW),
                                    nanosPerTick: Double(base.numer) / Double(max(base.denom, 1)))
    }

    /// Кнопка мыши или прокрутка при придержанных модификаторах (⇧-щелчок, ⌃-прокрутка): модификаторы и копия события —
    /// своими событиями на уровне HID, по порядку; исходное поглощается, иначе щелчок обогнал бы модификатор. Отпускание
    /// кнопки (`handle`) за копией не обгонит её: пока копия в пути, оно тоже уходит копией.
    private func mouse(_ event: CGEvent, behind: Bool) -> Bool {
        guard machine.holdsModifiers else { return deliver(event, behind: behind) }
        let strokes = machine.releaseHeldModifiers()
        guard let pid = frontPID(), !strokes.isEmpty else { return deliver(event, behind: behind) }
        send(strokes, route: .hid, pid: pid)
        return sendCopy(event)
    }

    /// Придержанные модификаторы — на ПК сейчас (таймер `modifierHoldLimit`). Отпускание, что уже стоит в очереди, их не
    /// обгонит: они в пути — оно уйдёт копией следом.
    private func releaseHeldModifiers() {
        guard machine.holdsModifiers else { return }
        let strokes = machine.releaseHeldModifiers()
        guard let pid = frontPID(), !strokes.isEmpty else { return }
        send(strokes, route: route, pid: pid)
    }

    /// Таймер придержки — для тестов (сработал раньше, чем перехват разобрал очередь).
    package func releaseHeldModifiersNow() { releaseHeldModifiers() }

    /// Модификатор придержан: через `modifierHoldLimit` без следующей клавиши — на ПК, как есть.
    private func scheduleHoldRelease() {
        holdTimer?.cancel()
        holdTimer = nil
        guard machine.holdsModifiers, tap != nil else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.releaseHeldModifiers() }
        }
        holdTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + MoonlightKeysMachine.modifierHoldLimit, execute: item)
    }
}

/// Предохранитель от петли (ревью #231, п. 2): больше `limit` своих последовательностей за `window` секунд — снять перехват.
/// Петля — сотни в секунду. Автоповтор удержанной замены (⌘Z, ⌘V, ⌘⌫) не считается вовсе: свои события, вернувшиеся
/// петлёй, автоповтором не помечены. Порог с запасом и над самым быстрым повтором (KeyRepeat 1 — ~66/с), если пометки нет.
package struct LoopFuse: Equatable, Sendable {
    package static let limit = 120
    package static let window: TimeInterval = 1
    private var times: [TimeInterval] = []

    package init() {}

    /// Записать отправку; true — порог превышен. Автоповтор (`keyboardEventAutorepeat == 1`) не считается.
    package mutating func record(at now: TimeInterval, autorepeat: Bool = false) -> Bool {
        guard !autorepeat else { return false }
        times.append(now)
        times.removeAll { now - $0 > Self.window }
        return times.count > Self.limit
    }
}

/// Диагностика задержек (06.12, «зажимает и печатает буквы»): сколько настоящие нажатия и отпускания клавиш шли до
/// перехвата. Перехват работает на главном потоке Mac Utils; отпускание, опоздавшее больше чем на ~0,5 с, Sunshine
/// превращает в повтор буквы. В журнал — не чаще раза в `window` секунд и только если опоздание было заметным; без кодов
/// клавиш, только число событий и наибольшее опоздание.
package struct MoonlightKeysLag: Equatable, Sendable {
    package static let threshold: TimeInterval = 0.2
    package static let window: TimeInterval = 30
    private var started: TimeInterval?
    private var slow = 0
    private var worst: TimeInterval = 0

    package init() {}

    /// Метка времени события — в единицах `mach_absolute_time` (Apple silicon) или в наносекундах с запуска: годится
    /// та, что даёт правдоподобное опоздание (0…60 с).
    package static func lag(timestamp: UInt64, machNow: UInt64, nanosNow: UInt64, nanosPerTick: Double) -> TimeInterval? {
        guard timestamp > 0 else { return nil }
        if timestamp <= machNow {
            let seconds = Double(machNow - timestamp) * nanosPerTick / 1e9
            if seconds < 60 { return seconds }
        }
        if timestamp <= nanosNow {
            let seconds = Double(nanosNow - timestamp) / 1e9
            if seconds < 60 { return seconds }
        }
        return nil
    }

    /// Учесть опоздание события; строка для журнала — когда окно закончилось и в нём были опоздавшие события.
    package mutating func record(_ lag: TimeInterval?, at now: TimeInterval) -> String? {
        if let lag, lag >= Self.threshold {
            if started == nil { started = now }
            slow += 1
            worst = max(worst, lag)
        }
        guard let start = started, now - start >= Self.window else { return nil }
        let line = "\(slow) нажатий/отпусканий дошли до перехвата с опозданием ≥ \(Int(Self.threshold * 1000)) мс, наибольшее \(Int(worst * 1000)) мс — главный поток Mac Utils был занят"
        started = nil
        slow = 0
        worst = 0
        return line
    }
}
