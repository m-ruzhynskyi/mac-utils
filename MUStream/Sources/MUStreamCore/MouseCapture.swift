import CoreGraphics

/// Захоплення миші: курсор Mac сховано й прив’язано, на ПК ідуть зсуви, а не місце курсора. Курсор ПК Sunshine малює у відео.
/// Без системи: каже лише, коли захопити й коли відпустити.
///
/// Чи захоплювати — одне налаштування (`isEnabled`): ⌃⌥⇧M перемикає й зберігає його. Вхід у повний екран, повернення
/// фокуса й нове підключення його не змінюють, лише застосовують: увімкнено — на весь екран захоплюється одразу, у вікні —
/// клацанням по картинці (щоб лишалися заголовок і кнопки); вимкнено — не захоплюється ніде.
public struct MouseCapture: Equatable, Sendable {
    /// Налаштування «захоплювати мишу».
    public private(set) var isEnabled: Bool
    /// Курсор зараз захоплено.
    public private(set) var isCaptured = false
    /// Курсор тимчасово віддано macOS (Mission Control, блокування екрана). На весь екран повертає рух над картинкою
    /// (`release`, потім `windowReady`), у вікні — клацання або ⌃⌥⇧M.
    public private(set) var isSuspended = false

    public init(enabled: Bool = false) { isEnabled = enabled }

    /// ⌃⌥⇧M перемикає налаштування: увімкнене — вимкнути й відпустити курсор (і тоді, коли його ще не захоплено:
    /// у вікні до клацання чи після Mission Control); вимкнене — увімкнути й захопити (у вікні теж, одразу).
    public mutating func toggle(canCapture: Bool) {
        let on = !isEnabled
        isEnabled = on
        (isCaptured, isSuspended) = (on && canCapture, false)
    }

    /// Вікно стало ключовим, змінилося чи з’явилася картинка. На весь екран захоплюємо одразу; у звичайному вікні — лише
    /// клацанням по картинці, щоб можна було взятися за заголовок і кнопки.
    /// Курсор, відданий macOS, так не повертається: вікно може лишатися ключовим і під екраном блокування.
    public mutating func windowReady(fullScreen: Bool, canCapture: Bool) {
        if fullScreen, isEnabled, canCapture, !isSuspended { (isCaptured, isSuspended) = (true, false) }
    }

    /// Клацання по картинці. true — воно лише захопило курсор, на ПК не йде.
    public mutating func click(fullScreen: Bool, canCapture: Bool) -> Bool {
        guard isEnabled, !isCaptured, canCapture else { return false }
        (isCaptured, isSuspended) = (true, false)
        return true
    }

    /// Втрата фокуса, ⌘H, ⌃⌥⇧F, ⌃⌥⇧Q, кінець сеансу. Вибір лишається: після повернення курсор захопиться знову.
    public mutating func release() { (isCaptured, isSuspended) = (false, false) }

    /// Курсор потрібен macOS, а вікно лишається ключовим, тож події про повернення не буде.
    public mutating func suspend() { if isCaptured { (isCaptured, isSuspended) = (false, true) } }

    /// Чи переставляти курсор до середини вікна. Не треба, якщо він і так далеко від країв і панелі.
    public static func needsWarp(_ cursor: CGPoint, in window: CGRect) -> Bool {
        !window.insetBy(dx: window.width / 4, dy: window.height / 4).contains(cursor)
    }
}

/// Помічає, що миша пішла повз вікно: Mission Control, Центр сповіщень, екран блокування, заставка, панель поверх
/// картинки. Про Mission Control macOS не повідомляє, а наше вікно лишається ключовим.
public struct MouseWatch: Sendable {
    private var moves: UInt32, received: Int, missed = 0
    /// Системні вікна над нашим на момент захоплення; nil — ще не прочитано.
    private var known: Set<Int>?

    /// `moves` — рухи миші в системі, `received` — у вікні.
    public init(moves: UInt32, received: Int) { (self.moves, self.received) = (moves, received) }

    /// Список вікон читається не на головному потоці; перший після захоплення — точка відліку.
    public mutating func saw(_ overlays: Set<Int>) { if known == nil { known = overlays } }

    /// Системне вікно над нашим, якого до захоплення не було.
    public func isCovered(by now: Set<Int>) -> Bool { known.map { !now.isSubset(of: $0) } ?? false }

    /// true — курсор треба віддати. Один пропуск не рахується: подія могла ще чекати в черзі.
    public mutating func isLost(moves: UInt32, received: Int, overlays: Set<Int>) -> Bool {
        missed = moves != self.moves && received == self.received ? missed + 1 : 0
        (self.moves, self.received) = (moves, received)
        return missed >= 2 || isCovered(by: overlays)
    }

    /// Вікно системи поверх нашого.
    public struct Window: Sendable {
        public var number: Int, owner: Int32, layer: Int, alpha: Double, bounds: CGRect
        public init(number: Int, owner: Int32, layer: Int, alpha: Double, bounds: CGRect) {
            (self.number, self.owner, self.layer, self.alpha, self.bounds) = (number, owner, layer, alpha, bounds)
        }
    }

    /// Mission Control (вікна Dock) і Центр сповіщень: видимі, на нашому вікні й майже на всю його висоту. Смуга Dock,
    /// банери сповіщень і вікна на іншому моніторі не рахуються.
    public static func overlays(_ windows: [Window], owners: Set<Int32>, over frame: CGRect) -> Set<Int> {
        Set(windows.filter { w in
            let part = w.bounds.intersection(frame)
            return owners.contains(w.owner) && w.layer >= 0 && w.alpha > 0.01 && part.width > 1 && part.height >= frame.height * 0.9
        }.map(\.number))
    }

    /// Звичайні вікна інших програм (рівень 0, непрозорі) разом закривають щонайменше половину картинки: ⌘Tab у браузер на
    /// тому ж екрані, браузер і термінал поруч. Оверлеї скриншота, заставка, рядок меню, Dock, меню — вищі рівні; вікна на
    /// іншому моніторі — не над картинкою. Площа об’єднання — за сіткою точок (перетини не рахуються двічі).
    public static func covered(_ windows: [Window], except own: Int32, over frame: CGRect) -> Bool {
        coverage(windows, except: [own], over: frame).covers
    }

    /// Покриття картинки звичайними вікнами інших програм: частка площі (об’єднання) і чи є над нею бодай одне.
    /// «Закрито» — від половини. Частка рахується від кадру картинки, а в `.cover` він міняється разом із режимом екрана
    /// (1280×832 ↔ 1710×1112 pt): вікно 1000×700 pt — 66 % і 33 %. Тому знову 1:1 вмикає лише повернення фокуса, а не
    /// покриття (див. `StreamWindow.updateDisplayMode`). `top` — власник верхнього з цих вікон (pid), для журналу.
    public struct Coverage: Equatable, Sendable {
        public var fraction: Double, any: Bool, top: Int32?
        public init(fraction: Double, any: Bool, top: Int32? = nil) { (self.fraction, self.any, self.top) = (fraction, any, top) }
        public static let none = Coverage(fraction: 0, any: false)
        public var covers: Bool { fraction >= 0.5 }
    }

    public static func coverage(_ windows: [Window], except owners: Set<Int32>, over frame: CGRect) -> Coverage {
        guard frame.width > 0, frame.height > 0 else { return .none }
        // Список — згори вниз (так його віддає `CGWindowListCopyWindowInfo`): перше — верхнє.
        let above = windows.filter { w in
            let part = w.bounds.intersection(frame)
            return !owners.contains(w.owner) && w.layer == 0 && w.alpha > 0.5 && !part.isNull && part.width >= 1 && part.height >= 1
        }
        let normal = above.map(\.bounds)
        guard !normal.isEmpty else { return .none }
        let side = 24
        var hit = 0
        for i in 0..<side {
            for j in 0..<side {
                let p = CGPoint(x: frame.minX + (Double(i) + 0.5) * frame.width / Double(side), y: frame.minY + (Double(j) + 0.5) * frame.height / Double(side))
                if normal.contains(where: { $0.contains(p) }) { hit += 1 }
            }
        }
        return Coverage(fraction: Double(hit) / Double(side * side), any: true, top: above.first?.owner)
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
