import CoreGraphics
import Foundation

/// Активный перехват на своём потоке: занятый главный поток Mac Utils не задерживает клавиши. Обработчик решает сразу,
/// действия отправляет на главный поток асинхронно. Поток общий на все такие перехваты: если без чужого ответа не обойтись
/// (окно Windows App перед ⌘Q), ждать его — с коротким пределом, много меньше тайм-аута системы (около 1 с).
/// Для перехватов, которые нужны и поверх удалённого стола (раскладка окон, клавиатура Mac в Windows App).
package final class BackgroundEventTap: @unchecked Sendable {
    package typealias Handler = @Sendable (CGEventType, CGEvent) -> Bool

    /// Живёт, пока перехват стоит: callback держит его, а не сам перехват, — снять можно из любого потока.
    final class Box: @unchecked Sendable {
        let name: String
        let handler: Handler
        let onDisabled: @Sendable () -> Void
        /// Пишется до включения перехвата и после снятия — только на потоке перехвата.
        var port: CFMachPort?
        var source: CFRunLoopSource?
        private let lock = NSLock()
        private var stopping = false

        /// Выключить насовсем: о нашем же выключении система сообщает событием отключения, и включать обратно нельзя.
        func stop(_ disable: () -> Void) {
            lock.withLock {
                stopping = true
                disable()
            }
        }

        /// Включить снова, если отключили не мы. false — перехват снимают.
        func reenable(_ enable: () -> Void) -> Bool {
            lock.withLock {
                guard !stopping else { return false }
                enable()
                return true
            }
        }

        init(name: String, handler: @escaping Handler, onDisabled: @escaping @Sendable () -> Void) {
            self.name = name
            self.handler = handler
            self.onDisabled = onDisabled
        }
    }

    private let name: String
    private let types: [CGEventType]
    private let handler: Handler
    private let onDisabled: @Sendable () -> Void
    private let lock = NSLock()
    private var box: Box?

    /// `onDisabled` — macOS отключала перехват (уже включён снова): события могли пропасть. Зовётся на потоке перехвата.
    package init(_ name: String, types: [CGEventType], onDisabled: @escaping @Sendable () -> Void = {}, handler: @escaping Handler) {
        self.name = name
        self.types = types
        self.handler = handler
        self.onDisabled = onDisabled
    }

    deinit { stop() }

    @discardableResult
    package func start() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let port = box?.port {
            CGEvent.tapEnable(tap: port, enable: true)
            return true
        }
        let box = Box(name: name, handler: handler, onDisabled: onDisabled)
        let info = Unmanaged.passRetained(box)
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let port = box.port, box.reenable({ CGEvent.tapEnable(tap: port, enable: true) }) {
                        Log.tap.notice("перехват «\(box.name, privacy: .public)» отключён — включаю снова (код \(type.rawValue, privacy: .public))")
                        box.onDisabled()
                    }
                    return Unmanaged.passUnretained(event)
                }
                return box.handler(type, event) ? Unmanaged.passUnretained(event) : nil
            },
            userInfo: info.toOpaque()
        ) else {
            info.release()
            return false
        }
        box.port = port
        box.source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        let loop = EventTapThread.shared.runLoop
        CFRunLoopAddSource(loop, box.source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        CFRunLoopWakeUp(loop)
        self.box = box
        return true
    }

    package func stop() {
        lock.lock()
        let box = self.box
        self.box = nil
        lock.unlock()
        guard let box, let port = box.port else { return }
        box.stop { CGEvent.tapEnable(tap: port, enable: false) }
        // Остальное — на потоке перехвата: обработчик в это время точно не выполняется.
        let loop = EventTapThread.shared.runLoop
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
            box.port = nil
            if let source = box.source { CFRunLoopRemoveSource(loop, source, .commonModes) }
            box.source = nil
            CFMachPortInvalidate(port)
            Unmanaged.passUnretained(box).release()
        }
        CFRunLoopWakeUp(loop)
    }
}

/// Один поток на все фоновые перехваты: спит, пока нет событий.
private final class EventTapThread: @unchecked Sendable {
    static let shared = EventTapThread()
    let runLoop: CFRunLoop

    private init() {
        final class Holder: @unchecked Sendable { var loop: CFRunLoop? }
        let holder = Holder()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            holder.loop = CFRunLoopGetCurrent()
            // Без источников run loop сразу завершился бы: порт держит его живым.
            RunLoop.current.add(NSMachPort(), forMode: .common)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "macutils.event-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        runLoop = holder.loop!
    }
}
