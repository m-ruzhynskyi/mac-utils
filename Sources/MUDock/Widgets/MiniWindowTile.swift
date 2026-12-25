import AppKit
import CoreMedia
import MUCore
import ScreenCaptureKit

/// Идущий захват: в тестах — подмена.
@MainActor
package protocol MiniWindowCapture: AnyObject {
    func update(_ plan: MiniWindowPlan) async
    func stop() async
}

/// Обращения к системе (в тестах — подмена: экран не снимаем, разрешений не просим).
package struct MiniWindowSystem {
    package typealias Frame = @MainActor (IOSurface, [UInt8]) -> Void
    /// Окна для выбора и поиска; `known` — уже выбранные: без «Универсального доступа» о свёрнутых иначе не узнать.
    package var windows: @MainActor (_ known: [CGWindowID]) -> [DockWidgetWindow] = { DockController.shared.widgetWindows(known: $0) }
    /// Окна «Скрытого экрана» из последнего списка: они не закрыты, а спрятаны, и показывать их нельзя (D9).
    package var concealed: @MainActor () -> Set<CGWindowID> = { DockController.shared.concealedWindows }
    /// «Скрытый экран» убрал Dock на время звонка: вытащенных окон тоже не видно.
    package var isPanelAway: @MainActor () -> Bool = { DockController.shared.environment.isAway() }
    package var onScreen: @MainActor () -> [(id: CGWindowID, frame: CGRect)] = { CGWindowEntry.onScreen().map { ($0.id, $0.frame) } }
    package var canCapture: @MainActor () -> Bool = { !AppEnvironment.isRunningTests && Permissions.screenRecording }
    package var requestCapture: @MainActor () -> Void = {
        guard ScreenOutput.mayShow("Dock: запрос «Записи экрана»") else { return }
        Permissions.requestScreenRecording()
        Permissions.open(.screenRecording)
    }
    /// Сколько секунд назад человек щёлкал или печатал.
    package var sincePress: @MainActor () -> TimeInterval = {
        [CGEventType.leftMouseDown, .keyDown].map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
    }
    package var frontPID: @MainActor () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    /// Экран заблокирован или погас.
    package var isAway: @MainActor () -> Bool = { DockController.isLocked || CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
    package var now: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    package var displays: @MainActor () -> [DockDisplay] = { DockController.widgetDisplays() }
    package var panels: @MainActor () -> [CGDirectDisplayID] = { DockController.shared.panelDisplays() }
    package var displayKey: @MainActor (CGDirectDisplayID) -> String = { DockController.uuid(of: $0) }
    /// Экраны для вытащенных окон: свои виртуальные дисплеи человек не видит.
    package var areas: @MainActor () -> [PopoutPlace.Area] = {
        NSScreen.visibleToUser.compactMap { screen in screen.displayID.map { PopoutPlace.Area(key: DockController.uuid(of: $0), frame: screen.visibleFrame) } }
    }
    package var show: @MainActor (DockWidgetWindow) -> Void = { DockController.shared.show(window: $0) }
    package var capture: @MainActor (CGWindowID, MiniWindowPlan, @escaping Frame, @escaping @MainActor (Bool) -> Void) async throws -> MiniWindowCapture = {
        try await LiveCapture($0, $1, onFrame: $2, onStop: $3)
    }

    package init() {}
}

@MainActor
private final class LiveCapture: MiniWindowCapture {
    private let stream: WindowStream

    init(_ id: CGWindowID, _ plan: MiniWindowPlan, onFrame: @escaping MiniWindowSystem.Frame, onStop: @escaping @MainActor (Bool) -> Void) async throws {
        guard let window = try await WindowStream.window(id) else { throw CocoaError(.featureUnsupported) }
        let isWatch = plan.isWatch
        stream = try WindowStream(window: window, configuration: Self.configuration(plan), inspect: { isWatch ? WatchPrint.of($0) : MiniWindowPrint.of($0) }, onFrame: onFrame, onStop: onStop)
        try await stream.start()
    }

    func update(_ plan: MiniWindowPlan) async { await stream.update(Self.configuration(plan)) }
    func stop() async { await stream.stop() }

    private static func configuration(_ plan: MiniWindowPlan) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.sourceRect = plan.source
        config.width = plan.width
        config.height = plan.height
        config.pixelFormat = kCVPixelFormatType_32BGRA
        // Область берём из полной картинки Retina, а не из уменьшенного окна.
        config.captureResolution = .best
        config.preservesAspectRatio = true
        config.showsCursor = false
        config.capturesAudio = false
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(plan.fps))
        config.queueDepth = 3
        config.ignoreShadowsSingleWindow = true
        return config
    }
}

/// Последний кадр плитки: один на все панели, карточку и вытащенное окно. Только в памяти (W10).
@MainActor
package final class MiniWindowPicture {
    private let views = NSHashTable<NSView>.weakObjects()
    package private(set) var surface: IOSurface?

    package init() {}

    package func set(_ surface: IOSurface?) {
        self.surface = surface
        for view in views.allObjects { apply(to: view) }
    }

    func attach(_ view: NSView) { views.add(view); apply(to: view) }

    private func apply(to view: NSView) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.layer?.contents = surface
        CATransaction.commit()
    }
}

/// Одна плитка: находит своё окно, держит захват, пока её видно, и решает, что показать.
@MainActor
package final class MiniWindowTile: ObservableObject {
    package enum Status: Equatable {
        case waiting, live, paused, missing, ambiguous, denied
        /// Окно ушло на «Скрытый экран»: ни картинки, ни заголовка.
        case concealed
        /// Человек остановил захват кнопкой macOS: снова — только по клику.
        case stopped
        /// Показывать нечего: ни кадра, ни заголовка окна.
        package var isGone: Bool { [.missing, .ambiguous, .denied, .concealed].contains(self) }
    }
    /// Окна нет, но кадр был недавно: сразу не судим — список окон на миг бывает неполным.
    package static let missesForClosed = 3
    package static let pauseAfter: TimeInterval = 3
    package static let retryAfter: TimeInterval = 5

    package private(set) var config: MiniWindowConfig
    package let picture = MiniWindowPicture()
    @Published package private(set) var status = Status.waiting
    /// Плитка красная: область изменилась или картинка замерла.
    @Published package private(set) var hasDot = false
    /// Само окно убрано с экрана.
    @Published package private(set) var isParked = false
    package private(set) var window: DockWidgetWindow?

    private let system: MiniWindowSystem
    private lazy var feed = MiniWindowFeed(system: system, onFrame: { [weak self] in self?.frame($0, $1) }, onStoppedByUser: { [weak self] in self?.set(.stopped) })
    /// Слежение за областью: свой мелкий захват, картинка с него никому не нужна.
    private lazy var watch = MiniWindowFeed(system: system, onFrame: { [weak self] in self?.watched($1) }, onStoppedByUser: { [weak self] in self?.set(.stopped) })
    private var detector = WatchDetector()
    private var watchedSize: CGSize?
    private var wasParked = false
    private var lastFrame: TimeInterval?
    /// Отпечаток переживает паузу захвата: для «замерла».
    private var print: [UInt8] = []
    private var printOf: (window: CGWindowID, source: CGRect)?
    private var misses = 0
    /// Окна той же программы, открытые вместе с нашим, и размер нашего: по ним узнаём, что новое окно — вместо закрытого.
    private var siblings: Set<CGWindowID> = []
    private var lastSize: CGSize?
    /// Окно открылось само и могло выйти вперёд без человека: просмотренным считаем после его нажатия.
    private var appearedAt: TimeInterval?
    private var signal: MiniWindowSignal

    package init(_ config: MiniWindowConfig, system: MiniWindowSystem) {
        self.config = config
        self.system = system
        signal = MiniWindowSignal(config.signal)
        detector = WatchDetector(ignored: Set(config.ignored))
    }

    package var isCapturing: Bool { feed.isWanted }
    package var isWatching: Bool { watch.isWanted }
    /// Имя для подписи: заголовок закрытого или спрятанного окна не показываем.
    package var name: String { status.isGone ? config.appName : config.name }

    /// Клик по остановленной плитке.
    package func resume() {
        feed.resume()
        watch.resume()
        if status == .stopped { set(.waiting) }
    }

    package func apply(_ config: MiniWindowConfig) {
        var config = config
        // Заголовок плитка знает свежее настроек: туда он попадает не сразу.
        if config.windowID == self.config.windowID, config.pid == self.config.pid { (config.title, config.appName) = (self.config.title, self.config.appName) }
        guard config != self.config else { return }
        let isOther = config.windowID != self.config.windowID || config.pid != self.config.pid
        if config.signal != self.config.signal { signal = MiniWindowSignal(config.signal); hasDot = false }
        // Другая область — другая точка отсчёта.
        if isOther || config.signal != self.config.signal || config.watched != self.config.watched || config.ignored != self.config.ignored { resetWatch(ignored: config.ignored) }
        if isOther { stop(); picture.set(nil); status = .waiting; misses = 0; lastFrame = nil; signal = MiniWindowSignal(config.signal); hasDot = false; feed.forget(); watch.forget(); (siblings, lastSize, appearedAt, window) = ([], nil, nil, nil) }
        self.config = config
        objectWillChange.send()
    }

    /// Просмотрено: красное снято, нынешний вид — новая точка отсчёта.
    package func clearDot() { signal.clear(); detector.clear(); hasDot = false }

    /// Место, где изменилось: «Не реагировать на это место».
    package var changedPlace: Set<Int> { detector.placeWithEdges }

    private func resetWatch(ignored: [Int]) {
        detector = WatchDetector(ignored: Set(ignored))
        watchedSize = nil
        if config.signal == .changed { hasDot = false }
    }

    /// Плитка никому не нужна (панель спряталась, экран заблокирован): захват остановлен (W9), последний кадр остаётся.
    package func stop() {
        feed.stop()
        watch.stop()
        signal.tick(now: system.now(), isVisible: false, isWatched: false)
    }

    package func match(in windows: [DockWidgetWindow], taken: Set<CGWindowID> = []) -> MiniWindowMatch {
        MiniWindowMatch.find(config, in: windows, siblings: siblings, taken: taken, size: lastSize)
    }

    /// Раз в секунду, пока плитку видно или за ней следят, и сразу при смене её размера. `target` — в точках; nil — картинку
    /// никто не видит. `isParked` — само окно убрано с экрана.
    package func tick(windows: [DockWidgetWindow], onScreen: [(id: CGWindowID, frame: CGRect)], concealed: Set<CGWindowID> = [], target: CGSize?, scale: CGFloat,
                      taken: Set<CGWindowID> = [], watches: Bool = false, isParked: Bool = false) {
        guard system.canCapture() else { return lose(.denied) }
        let now = system.now()
        switch match(in: windows, taken: taken) {
        case .found(let found):
            misses = 0
            let isOther = window.map { $0.id != found.id } ?? false
            if isOther {
                detector.forget()
                // Кадр закрытого окна не держим и до первого нового.
                picture.set(nil)
                (lastFrame, print, printOf) = (nil, [], nil)
            }
            if isOther || status == .missing || status == .ambiguous {
                watchedSize = nil
                if config.signal == .changed { (appearedAt, _) = (now, detector.appear()) }
            }
            siblings = Set(windows.filter { $0.bundleID == found.bundleID && $0.id != found.id }.map(\.id))
            lastSize = found.frame.size
            window = found
            rebind(found)
            let isWatched = !isParked && isSeen(isWatched(found, windows, onScreen), now)
            if isParked != self.isParked { self.isParked = isParked }
            follow(found, now: now, watches: watches, isParked: isParked, isWatched: isWatched)
            guard let target else {
                feed.stop()
                signal.tick(now: now, isVisible: false, isWatched: false)
                return showSignal()
            }
            let plan = MiniWindowPlan(window: found.frame.size, crop: config.shown, target: target, scale: scale, isSmooth: config.isSmooth)
            if printOf?.window != found.id || printOf?.source != plan.source { (print, printOf) = ([], (found.id, plan.source)) }
            feed.run(found.id, plan, now: now)
            // Закрытое другим окно может и не рисовать: тишина от него — не «замерла».
            let isVisible = found.isOnScreen && !MiniWindowCover.isCovered(found.id, in: onScreen)
            signal.tick(now: now, isVisible: isVisible && feed.isRunning, isWatched: isWatched)
            showSignal()
            let isSilent = lastFrame.map { now - $0 >= Self.pauseAfter } ?? true
            set(feed.stoppedWindow == found.id ? .stopped : (!found.isOnScreen || !feed.isWanted && lastFrame != nil) && isSilent ? .paused : lastFrame == nil ? .waiting : .live)
        case .ambiguous:
            lose(.ambiguous)
        // Спрятали — сразу, без ожидания: это не миг неполного списка.
        case .missing where concealed.contains(config.windowID):
            lose(.concealed)
        case .missing:
            misses += 1
            guard misses >= Self.missesForClosed else { return }
            lose(.missing)
        }
    }

    private func follow(_ found: DockWidgetWindow, now: TimeInterval, watches: Bool, isParked: Bool, isWatched: Bool) {
        guard watches, config.signal == .changed else { return watch.stop() }
        if watchedSize != found.frame.size || wasParked != isParked {
            if watchedSize != nil { detector.settle(now: now) }
            (watchedSize, wasParked) = (found.frame.size, isParked)
        }
        watch.run(found.id, .watching(config.watched, of: found.frame.size), now: now)
        detector.tick(now: now, isWatched: isWatched)
    }

    /// Для снимков интерфейса.
    package func demo(isRed: Bool, isParked: Bool) { (hasDot, self.isParked) = (isRed, isParked) }

    private func watched(_ print: [UInt8]) { detector.frame(print, now: system.now()) }

    private func showSignal() {
        let isOn = config.signal == .changed ? detector.isOn : signal.isOn
        if isOn != hasDot { hasDot = isOn }
    }

    /// Показывать больше нечего: захват, кадр и отпечаток не держим.
    private func lose(_ status: Status) {
        if feed.isWanted || watch.isWanted { stop() }
        if picture.surface != nil { picture.set(nil) }
        (window, lastFrame, print, printOf) = (nil, nil, [], nil)
        feed.forget()
        watch.forget()
        if isParked { isParked = false }
        watchedSize = nil
        // Звонок кончился, окно закрылось, а человек красного не видел — плитка так и остаётся красной.
        if status == .missing || status == .ambiguous { detector.forget() } else { resetWatch(ignored: config.ignored) }
        signal.clear()
        showSignal()
        set(status)
    }

    private func isSeen(_ isWatched: Bool, _ now: TimeInterval) -> Bool {
        guard let appearedAt else { return isWatched }
        if isWatched, now - system.sincePress() <= appearedAt { return false }
        self.appearedAt = nil
        return isWatched
    }

    /// Человек сейчас в этом окне: программа впереди, и первым из её окон стоит оно.
    private func isWatched(_ found: DockWidgetWindow, _ windows: [DockWidgetWindow], _ onScreen: [(id: CGWindowID, frame: CGRect)]) -> Bool {
        guard found.isOnScreen, system.frontPID() == found.pid else { return false }
        let own = Set(windows.filter { $0.pid == found.pid }.map(\.id))
        return onScreen.first { own.contains($0.id) }?.id == found.id
    }

    private func set(_ status: Status) { if status != self.status { self.status = status } }

    private func rebind(_ found: DockWidgetWindow) {
        var next = config
        (next.windowID, next.pid, next.appName) = (found.id, found.pid, found.appName)
        if !found.title.isEmpty { next.title = found.title }
        guard next != config else { return }
        config = next
        objectWillChange.send()
    }

    private func frame(_ surface: IOSurface, _ print: [UInt8]) {
        picture.set(surface)
        let now = system.now()
        lastFrame = now
        if status == .waiting || status == .paused { status = .live }
        let isChanged = !self.print.isEmpty && MiniWindowPrint.isChanged(self.print, print)
        // Опорный отпечаток меняем только вместе с заметным изменением: медленные перемены тоже накопятся.
        if self.print.isEmpty || isChanged { self.print = print }
        guard isChanged else { return }
        signal.change(now: now)
    }
}
