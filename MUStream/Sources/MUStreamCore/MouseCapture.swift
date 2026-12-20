/// Захоплення миші: курсор Mac сховано й прив’язано, на ПК ідуть зсуви, а не місце курсора. Курсор ПК Sunshine малює у відео.
/// Без системи: каже лише, коли захопити й коли відпустити.
///
/// На весь екран — завжди: інакше камера в грі впирається в край, а кути, Dock і рядок меню Mac реагують на курсор.
/// У звичайному вікні — лише для гри: чи прихований курсор на ПК, Sunshine не повідомляє. ⌃⌥⇧M змінює вибір для
/// поточного вигляду вікна, до кінця сеансу.
public struct MouseCapture: Equatable, Sendable {
    private var inFullScreen = true
    private var inWindow: Bool
    /// Курсор зараз захоплено.
    public private(set) var isCaptured = false

    public init(app: String = "") { inWindow = !HostApp.isDesktop(app) }

    public func isOn(fullScreen: Bool) -> Bool { fullScreen ? inFullScreen : inWindow }

    /// ⌃⌥⇧M: увімкнути й захопити одразу або вимкнути й відпустити.
    public mutating func toggle(fullScreen: Bool, canCapture: Bool) {
        if fullScreen { inFullScreen.toggle() } else { inWindow.toggle() }
        isCaptured = isOn(fullScreen: fullScreen) && canCapture
    }

    /// Вікно стало ключовим, змінилося чи з’явилася картинка. На весь екран захоплюємо одразу; у звичайному вікні — лише
    /// клацанням по картинці, щоб можна було взятися за заголовок і кнопки.
    public mutating func windowReady(fullScreen: Bool, canCapture: Bool) {
        if fullScreen, inFullScreen, canCapture { isCaptured = true }
    }

    /// Клацання по картинці. true — воно лише захопило курсор, на ПК не йде.
    public mutating func click(fullScreen: Bool, canCapture: Bool) -> Bool {
        guard isOn(fullScreen: fullScreen), !isCaptured, canCapture else { return false }
        isCaptured = true
        return true
    }

    /// Втрата фокуса, ⌘H, ⌃⌥⇧F, ⌃⌥⇧Q, кінець сеансу. Вибір лишається: після повернення курсор захопиться знову.
    public mutating func release() { isCaptured = false }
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
