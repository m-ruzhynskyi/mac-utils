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
    package var frontPID: @MainActor () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    /// Экран заблокирован или погас.
    package var isAway: @MainActor () -> Bool = { DockController.isLocked || CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
    package var now: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    package var displays: @MainActor () -> [DockDisplay] = { DockController.widgetDisplays() }
    package var panels: @MainActor () -> [CGDirectDisplayID] = { DockController.shared.panelDisplays() }
    package var displayKey: @MainActor (CGDirectDisplayID) -> String = { DockController.uuid(of: $0) }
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
        stream = try WindowStream(window: window, configuration: Self.configuration(plan), inspect: { MiniWindowPrint.of($0) }, onFrame: onFrame, onStop: onStop)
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
    @Published package private(set) var hasDot = false
    package private(set) var window: DockWidgetWindow?

    private struct Wanted: Equatable { let window: CGWindowID; let plan: MiniWindowPlan }
    private let system: MiniWindowSystem
    private var capture: MiniWindowCapture?
    private var current: Wanted?
    private var generation = 0
    private var retryAt: TimeInterval = 0
    private var lastFrame: TimeInterval?
    /// Отпечаток переживает паузу захвата: что изменилось, пока панель была спрятана, тоже видно (W7).
    private var print: [UInt8] = []
    private var printOf: (window: CGWindowID, source: CGRect)?
    private var misses = 0
    /// Захват этого окна остановил человек.
    private var stoppedWindow: CGWindowID?
    private var signal: MiniWindowSignal

    package init(_ config: MiniWindowConfig, system: MiniWindowSystem) {
        self.config = config
        self.system = system
        signal = MiniWindowSignal(config.signal)
    }

    package var isCapturing: Bool { current != nil }
    /// Имя для подписи: заголовок закрытого или спрятанного окна не показываем.
    package var name: String { status.isGone ? config.appName : config.name }

    /// Клик по остановленной плитке.
    package func resume() {
        stoppedWindow = nil
        retryAt = 0
        if status == .stopped { set(.waiting) }
    }

    package func apply(_ config: MiniWindowConfig) {
        var config = config
        // Заголовок плитка знает свежее настроек: туда он попадает не сразу.
        if config.windowID == self.config.windowID, config.pid == self.config.pid { (config.title, config.appName) = (self.config.title, self.config.appName) }
        guard config != self.config else { return }
        let isOther = config.windowID != self.config.windowID || config.pid != self.config.pid
        if config.signal != self.config.signal { signal = MiniWindowSignal(config.signal); hasDot = false }
        if isOther { stop(); picture.set(nil); status = .waiting; misses = 0; lastFrame = nil; signal = MiniWindowSignal(config.signal); hasDot = false; stoppedWindow = nil }
        self.config = config
        objectWillChange.send()
    }

    package func clearDot() { signal.clear(); hasDot = false }

    /// Плитку никто не видит (панель спряталась, экран заблокирован): захват остановлен (W9), последний кадр остаётся.
    package func stop() {
        generation += 1
        current = nil
        let old = capture
        capture = nil
        if let old { Task { await old.stop() } }
        signal.tick(now: system.now(), isVisible: false, isWatched: false)
    }

    /// Раз в секунду, пока плитку видно, и сразу при смене её размера. `target` — в точках.
    package func tick(windows: [DockWidgetWindow], onScreen: [(id: CGWindowID, frame: CGRect)], concealed: Set<CGWindowID> = [], target: CGSize, scale: CGFloat) {
        guard system.canCapture() else { return lose(.denied) }
        let now = system.now()
        switch MiniWindowMatch.find(config, in: windows) {
        case .found(let found):
            misses = 0
            window = found
            rebind(found)
            run(Wanted(window: found.id, plan: MiniWindowPlan(window: found.frame.size, crop: config.crop, target: target, scale: scale, isSmooth: config.isSmooth)), now: now)
            // Закрытое другим окно может и не рисовать: тишина от него — не «замерла».
            let isVisible = found.isOnScreen && !MiniWindowCover.isCovered(found.id, in: onScreen)
            signal.tick(now: now, isVisible: isVisible && capture != nil, isWatched: isWatched)
            if signal.isOn != hasDot { hasDot = signal.isOn }
            let isSilent = lastFrame.map { now - $0 >= Self.pauseAfter } ?? true
            set(stoppedWindow == found.id ? .stopped : (!found.isOnScreen || current == nil && lastFrame != nil) && isSilent ? .paused : lastFrame == nil ? .waiting : .live)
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

    /// Показывать больше нечего: захват, кадр и отпечаток не держим.
    private func lose(_ status: Status) {
        if capture != nil || current != nil { stop() }
        if picture.surface != nil { picture.set(nil) }
        (window, lastFrame, print, printOf, stoppedWindow) = (nil, nil, [], nil, nil)
        if hasDot { clearDot() }
        set(status)
    }

    private var isWatched: Bool { system.frontPID() == config.pid && window?.isOnScreen == true }

    private func set(_ status: Status) { if status != self.status { self.status = status } }

    private func rebind(_ found: DockWidgetWindow) {
        var next = config
        (next.windowID, next.pid, next.appName) = (found.id, found.pid, found.appName)
        if !found.title.isEmpty { next.title = found.title }
        guard next != config else { return }
        config = next
        objectWillChange.send()
    }

    private func run(_ wanted: Wanted, now: TimeInterval) {
        guard wanted != current else { return }
        if printOf?.window != wanted.window || printOf?.source != wanted.plan.source {
            print = []
            printOf = (wanted.window, wanted.plan.source)
        }
        if let old = current, old.window == wanted.window {
            current = wanted
            if let capture { Task { await capture.update(wanted.plan) } }
            return
        }
        guard now >= retryAt, stoppedWindow != wanted.window else { return }
        stop()
        current = wanted
        let mine = generation
        let onFrame: MiniWindowSystem.Frame = { [weak self] in self?.frame($0, $1, mine) }
        let onStop: @MainActor (Bool) -> Void = { [weak self] in self?.stopped(mine, isByUser: $0) }
        Task {
            do {
                let started = try await system.capture(wanted.window, wanted.plan, onFrame, onStop)
                guard mine == generation else { return await started.stop() }
                capture = started
                // Пока запускали, плитку могли увеличить.
                if let plan = current?.plan, plan != wanted.plan { await started.update(plan) }
            } catch {
                Log.window.info("Dock: мини-окно не захвачено: \(error.localizedDescription, privacy: .public)")
                stopped(mine, isByUser: false)
            }
        }
    }

    private func stopped(_ mine: Int, isByUser: Bool) {
        guard mine == generation else { return }
        if isByUser { stoppedWindow = current?.window; set(.stopped) }
        generation += 1
        capture = nil
        current = nil
        retryAt = system.now() + Self.retryAfter
    }

    private func frame(_ surface: IOSurface, _ print: [UInt8], _ mine: Int) {
        guard mine == generation else { return }
        picture.set(surface)
        let now = system.now()
        lastFrame = now
        if status == .waiting || status == .paused { status = .live }
        let isChanged = !self.print.isEmpty && MiniWindowPrint.isChanged(self.print, print)
        // Опорный отпечаток меняем только вместе с заметным изменением: медленные перемены тоже накопятся.
        if self.print.isEmpty || isChanged { self.print = print }
        guard isChanged else { return }
        signal.change(now: now, isWatched: isWatched)
        if signal.isOn != hasDot { hasDot = signal.isOn }
    }
}
