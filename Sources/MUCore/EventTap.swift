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
    package init(types: [CGEventType], listenOnly: Bool = false, location: CGEventTapLocation = .cgSessionEventTap,
                 handler: @escaping Handler) {
        mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        self.listenOnly = listenOnly
        self.location = location
        self.handler = handler
    }

    /// Служебное событие об отключении tap (а не настоящий ввод).
    package static func isDisableEvent(_ type: CGEventType) -> Bool {
        type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
    }

    /// Забытый tap остаётся в run loop, а его callback держит неудерживаемую ссылку на уже освобождённый объект.
    deinit {
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    package var isRunning: Bool { port != nil }

    @discardableResult
    package func start() -> Bool {
        if let port {
            CGEvent.tapEnable(tap: port, enable: true)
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
        CGEvent.tapEnable(tap: port, enable: true)
        self.port = port
        self.source = source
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
    }

    private func dispatch(type: CGEventType, event: CGEvent) -> Bool {
        // macOS отключает «зависший» tap; включаем обратно.
        if Self.isDisableEvent(type) {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            lastDisableType = type
            onDisabled?()
            return true
        }
        return handler(type, event)
    }
}
