import CoreGraphics
import Foundation

/// Обёртка над CGEventTap на главном run loop.
/// Обработчик возвращает `true`, чтобы пропустить событие дальше,
/// и `false`, чтобы его поглотить.
@MainActor
package final class EventTap {
    package typealias Handler = @MainActor (CGEventType, CGEvent) -> Bool

    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private let mask: CGEventMask
    private let handler: Handler
    private let listenOnly: Bool
    private let location: CGEventTapLocation
    /// Имя для журнала: чей перехват macOS отключила.
    private let name: String

    /// Перехват выключен, но не снят: события идут мимо, Mac Utils их не задерживает.
    package internal(set) var isPaused = false
    /// Можно ли встать на паузу прямо сейчас (открыт переключатель, отпускание подменённой клавиши ещё впереди — нельзя).
    /// Состояние изменилось — позовите `refreshPause()`.
    package var canPause: @MainActor () -> Bool = { true }
    private let pausesInExcludedApps: Bool
    private var exclusionObserver: NSObjectProtocol?

    /// Вызывается, когда macOS отключила tap (обработчик не уложился во время или пользователь/система его выключили).
    /// За это время события могли пропасть (например, отпускание модификатора), поэтому владелец сбрасывает своё состояние
    /// («идёт перетаскивание», «панель открыта»), иначе оно остаётся навсегда.
    package var onDisabled: (@MainActor () -> Void)?
    /// Почему macOS отключила tap в последний раз (`tapDisabledByTimeout` / `tapDisabledByUserInput`) — для журнала в `onDisabled`.
    package private(set) var lastDisableType: CGEventType?

    /// `listenOnly` — события только наблюдаются: обработчик ничего не может поглотить, система не ждёт его ответа и
    /// не задерживает ввод. Для обработчиков, которые всегда возвращают `true` (мышь для раскладки окон, подсказки).
    /// `location` — уровень: сеанс (по умолчанию) или HID — раньше всех tap сеанса, в том числе чужих (прототип клавиш
    /// Moonlight сравнивает оба).
    /// `pausesInExcludedApps` — пока впереди программа из `AppExclusions` (удалённый стол, виртуальная машина), перехват
    /// выключен. Активный перехват живёт на главном потоке, и система ждёт его ответа на каждое нажатие: занят главный
    /// поток — клавиши опаздывают, а отпускание клавиши, опоздавшее к ПК, там выглядит залипанием. Обработчик в таких
    /// программах всё равно пропускал бы события как есть — значит, и стоять на пути ввода ему незачем.
    package init(_ name: String = "", types: [CGEventType], listenOnly: Bool = false, location: CGEventTapLocation = .cgSessionEventTap,
                 pausesInExcludedApps: Bool = false, handler: @escaping Handler) {
        self.name = name
        self.pausesInExcludedApps = pausesInExcludedApps
        mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        self.listenOnly = listenOnly
        self.location = location
        self.handler = handler
    }

    /// Служебное событие об отключении tap (а не настоящий ввод).
    package static func isDisableEvent(_ type: CGEventType) -> Bool {
        type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
    }

    package nonisolated static func reason(_ type: CGEventType) -> String {
        type == .tapDisabledByTimeout ? "по тайм-ауту (главный поток не ответил вовремя)" : "системой или вводом"  // l10n: data — строка лога
    }

    /// Забытый tap остаётся в run loop, а его callback держит неудерживаемую ссылку на уже освобождённый объект.
    deinit {
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let exclusionObserver { NotificationCenter.default.removeObserver(exclusionObserver) }
    }

    package var isRunning: Bool { port != nil }

    @discardableResult
    package func start() -> Bool {
        if let port {
            isPaused = wantsPause
            CGEvent.tapEnable(tap: port, enable: !isPaused)
            return true
        }
        let info = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(
            tap: location,
            place: .headInsertEventTap,
            options: listenOnly ? .listenOnly : .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let pass = MainActor.assumeIsolated { () -> Bool in
                    let tap = Unmanaged<EventTap>.fromOpaque(info).takeUnretainedValue()
                    return tap.dispatch(type: type, event: event)
                }
                return pass ? Unmanaged.passUnretained(event) : nil
            },
            userInfo: info
        ) else { return false }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.port = port
        self.source = source
        isPaused = wantsPause
        CGEvent.tapEnable(tap: port, enable: !isPaused)
        observeExclusions()
        return true
    }

    package func stop() {
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        port = nil
        source = nil
        isPaused = false
        if let exclusionObserver { NotificationCenter.default.removeObserver(exclusionObserver) }
        exclusionObserver = nil
    }

    // MARK: - Пауза

    private var wantsPause: Bool {
        Self.wantsPause(follows: pausesInExcludedApps, frontExcluded: AppExclusions.shared.isFrontExcluded, canPause: canPause())
    }

    package nonisolated static func wantsPause(follows: Bool, frontExcluded: Bool, canPause: Bool) -> Bool {
        follows && frontExcluded && canPause
    }

    private func observeExclusions() {
        guard pausesInExcludedApps, exclusionObserver == nil else { return }
        exclusionObserver = NotificationCenter.default.addObserver(forName: AppExclusions.didChangeNotification, object: nil,
                                                                   queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPause() }
        }
    }

    /// Пересчитать паузу. Включаемся сразу; выключаемся на следующем витке: звать могут из обработчика, и событие, на
    /// которое он ещё не ответил, не должно пропасть вместе с перехватом.
    package func refreshPause() {
        guard port != nil else { return }
        if !wantsPause { return setPaused(false) }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.port != nil, self.wantsPause else { return }
            self.setPaused(true)
        }
    }

    private func setPaused(_ paused: Bool) {
        guard paused != isPaused, let port else { return }
        isPaused = paused
        CGEvent.tapEnable(tap: port, enable: !paused)
    }

    package func dispatch(type: CGEventType, event: CGEvent) -> Bool {
        // macOS отключает «зависший» tap; включаем обратно.
        if Self.isDisableEvent(type) {
            // Отключили мы сами (пауза): система сообщает об этом тем же событием — включать обратно нельзя.
            guard !isPaused else { return true }
            Log.tap.notice("перехват «\(self.name, privacy: .public)» отключён \(Self.reason(type), privacy: .public) — включаю снова")
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            lastDisableType = type
            onDisabled?()
            return true
        }
        return handler(type, event)
    }
}
