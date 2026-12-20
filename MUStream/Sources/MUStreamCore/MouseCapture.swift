import CoreGraphics

/// Захоплення миші: курсор Mac сховано й прив’язано, на ПК ідуть зсуви, а не місце курсора. Курсор ПК Sunshine малює у відео.
/// Без системи: каже лише, коли захопити й коли відпустити.
///
/// Саме вмикається лише на весь екран: інакше камера в грі впирається в край, а кути, Dock і рядок меню Mac реагують на
/// курсор. У звичайному вікні — за ⌃⌥⇧M. Вибір окремий для кожного вигляду вікна й діє до кінця сеансу.
public struct MouseCapture: Equatable, Sendable {
    private var inFullScreen = true, inWindow = false
    /// Курсор зараз захоплено.
    public private(set) var isCaptured = false
    /// Курсор тимчасово віддано macOS (Mission Control, блокування екрана): повернеться з першим рухом над картинкою.
    public private(set) var isSuspended = false

    public init() {}

    public func isOn(fullScreen: Bool) -> Bool { fullScreen ? inFullScreen : inWindow }

    /// ⌃⌥⇧M: захоплений курсор відпустити, вільний — захопити.
    public mutating func toggle(fullScreen: Bool, canCapture: Bool) {
        let on = !isCaptured
        if fullScreen { inFullScreen = on } else { inWindow = on }
        (isCaptured, isSuspended) = (on && canCapture, false)
    }

    /// Вікно стало ключовим, змінилося чи з’явилася картинка. На весь екран захоплюємо одразу; у звичайному вікні — лише
    /// клацанням по картинці, щоб можна було взятися за заголовок і кнопки.
    public mutating func windowReady(fullScreen: Bool, canCapture: Bool) {
        if fullScreen, inFullScreen, canCapture { (isCaptured, isSuspended) = (true, false) }
    }

    /// Клацання по картинці. true — воно лише захопило курсор, на ПК не йде.
    public mutating func click(fullScreen: Bool, canCapture: Bool) -> Bool {
        guard isOn(fullScreen: fullScreen), !isCaptured, canCapture else { return false }
        (isCaptured, isSuspended) = (true, false)
        return true
    }

    /// Втрата фокуса, ⌘H, ⌃⌥⇧F, ⌃⌥⇧Q, кінець сеансу. Вибір лишається: після повернення курсор захопиться знову.
    public mutating func release() { (isCaptured, isSuspended) = (false, false) }

    /// Курсор потрібен macOS, а вікно лишається ключовим, тож події про повернення не буде.
    public mutating func suspend() { if isCaptured { (isCaptured, isSuspended) = (false, true) } }

    /// Миша знову рухається над картинкою. true — курсор захоплено.
    public mutating func resume(canCapture: Bool) -> Bool {
        guard isSuspended, canCapture else { return false }
        (isCaptured, isSuspended) = (true, false)
        return true
    }

    /// Чи переставляти курсор до середини вікна. Не треба, якщо він і так далеко від країв і панелі.
    public static func needsWarp(_ cursor: CGPoint, in window: CGRect) -> Bool {
        !window.insetBy(dx: window.width / 4, dy: window.height / 4).contains(cursor)
    }
}

/// Помічає, що миша пішла повз вікно: Mission Control, екран блокування, заставка, панель поверх картинки. Про Mission Control
/// macOS не повідомляє, а наше вікно лишається ключовим.
public struct MouseWatch: Sendable {
    private var moves: UInt32, received: Int, missed = 0
    private let overlays: Set<Int>

    /// `moves` — рухи миші в системі, `received` — у вікні, `overlays` — вікна Dock на весь екран до захоплення.
    public init(moves: UInt32, received: Int, overlays: Set<Int>) { (self.moves, self.received, self.overlays) = (moves, received, overlays) }

    /// Вікно Dock на весь екран, якого до захоплення не було.
    public func isCovered(by now: Set<Int>) -> Bool { !now.isSubset(of: overlays) }

    /// true — курсор треба віддати. Один пропуск не рахується: подія могла ще чекати в черзі.
    public mutating func isLost(moves: UInt32, received: Int, overlays: Set<Int>) -> Bool {
        missed = moves != self.moves && received == self.received ? missed + 1 : 0
        (self.moves, self.received) = (moves, received)
        return missed >= 2 || isCovered(by: overlays)
    }
}

/// Зсуви миші → цілі одиниці для ПК. Дробова решта накопичується, щоб повільний рух не губився.
public struct MouseDelta: Sendable {
    private var restX = 0.0, restY = 0.0
    public init() {}

    public mutating func add(dx: Double, dy: Double) -> (x: Int16, y: Int16) {
        func step(_ delta: Double, _ rest: inout Double) -> Int16 {
            guard delta.isFinite else { return 0 }
            let total = min(max(delta + rest, -32767), 32767), whole = total.rounded(.towardZero)
            rest = total - whole
            return Int16(whole)
        }
        return (step(dx, &restX), step(dy, &restY))
    }
}
