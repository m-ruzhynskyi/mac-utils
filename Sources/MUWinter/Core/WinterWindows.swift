import Foundation
import CoreGraphics

/// Окно другой программы глазами «Зимы»: только рамка и служебные признаки, без заголовков и содержимого
/// (CGWindowListCopyWindowInfo без разрешения «Запись экрана»).
package struct WinterWindow: Equatable, Sendable {
    package var id: Int
    package var pid: Int32
    /// Bundle ID владельца, если известен (для исключений).
    package var bundleID: String?
    /// Рамка в глобальных координатах экрана (y вниз от верха главного экрана), как отдаёт CGWindowList.
    package var frame: CGRect
    /// kCGWindowLayer: 0 — обычные окна.
    package var layer: Int
    package var alpha: Double
    /// Окно само скрыто от захвата экрана (kCGWindowSharingState == none).
    package var hiddenFromCapture: Bool

    package init(id: Int, pid: Int32, bundleID: String? = nil, frame: CGRect, layer: Int = 0, alpha: Double = 1, hiddenFromCapture: Bool = false) {
        self.id = id; self.pid = pid; self.bundleID = bundleID; self.frame = frame
        self.layer = layer; self.alpha = alpha; self.hiddenFromCapture = hiddenFromCapture
    }
}

/// Источник окон (в программе — CGWindowList, в тестах — список). Порядок — спереди назад.
package protocol WinterWindowSource: AnyObject {
    func windows() -> [WinterWindow]
}

/// Правила, какие окна получают сугроб, а какие только заслоняют.
package struct WinterSurfaceRules: Equatable, Sendable {
    /// Наш процесс: свои окна (оверлей, настройки Mac Utils) не считаются ни кромками, ни заслонками оверлея.
    package var ownPID: Int32
    package var noDriftApps: Set<String>
    /// Зима видна в захвате: окна, скрытые от захвата, не получают сугроб (иначе зритель угадает контур).
    package var showInCapture: Bool
    /// Окна нашего процесса, скрытые от захвата (окно-зеркало, подсказчик, «Скрытый экран»): они заслоняют, но кромки нет.
    package init(ownPID: Int32, noDriftApps: Set<String> = [], showInCapture: Bool = false) {
        self.ownPID = ownPID; self.noDriftApps = noDriftApps; self.showInCapture = showInCapture
    }
}

/// Кромка окна, на которой может лежать сугроб, с видимыми кусками.
package struct WindowEdge: Equatable, Sendable {
    package var windowID: Int
    package var frame: CGRect
    package var visible: [Span]
}

package enum WinterSurfaces {
    /// Окна, на которых лежит снег (на одном экране `screen` — глобальная рамка, y вниз), с учётом перекрытий.
    /// `ownWindowIDs` — окна самой «Зимы», их нет ни среди кромок, ни среди заслонок.
    package static func windowEdges(windows: [WinterWindow], screen: CGRect, menuBarBottom: Double,
                                    rules: WinterSurfaceRules, ownWindowIDs: Set<Int> = []) -> [WindowEdge] {
        var edges: [WindowEdge] = []
        var front: [CGRect] = []
        for w in windows where !ownWindowIDs.contains(w.id) && w.alpha > 0.01 && w.frame.width > 1 && w.frame.height > 1 {
            // Заслоняют все видимые окна ниже уровня оверлея (обычные, плавающие панели, Док не здесь).
            guard w.layer >= 0, w.layer < 20 else { continue }
            defer { front.append(w.frame) }
            guard w.layer == 0, mayCarry(w, rules: rules) else { continue }
            let f = w.frame
            guard f.width >= WinterConstants.minWindowWidth,
                  f.minY >= screen.minY + menuBarBottom + WinterConstants.menuBarGap,
                  f.minY < screen.maxY - 20,
                  f.maxX > screen.minX, f.minX < screen.maxX else { continue }
            // Полноэкранное или развёрнутое на весь экран окно — без сугроба.
            if f.width >= screen.width - 1, f.height >= screen.height - menuBarBottom - 1 { continue }
            let spans = DriftVisibility.visibleSpans(edge: Span(f.minX, f.maxX), y: f.minY, occluders: front,
                                                     clip: Span(screen.minX, screen.maxX), capHeight: WinterConstants.windowMaxHeight)
            if !spans.isEmpty { edges.append(WindowEdge(windowID: w.id, frame: f, visible: spans)) }
        }
        return edges
    }

    static func mayCarry(_ w: WinterWindow, rules: WinterSurfaceRules) -> Bool {
        if let b = w.bundleID, rules.noDriftApps.contains(b) { return false }
        // Жёсткий критерий ТЗ 3: при видимой в захвате зиме по снегу нельзя угадать скрытое от захвата окно.
        if rules.showInCapture, w.hiddenFromCapture { return false }
        return true
    }

    /// На экране полноэкранная программа: обычное окно закрывает весь экран вместе со строкой меню.
    package static func hasFullscreen(windows: [WinterWindow], screen: CGRect, ownPID: Int32) -> Bool {
        windows.contains { w in
            w.layer == 0 && w.pid != ownPID && w.alpha > 0.01
                && abs(w.frame.minX - screen.minX) < 1 && abs(w.frame.minY - screen.minY) < 1
                && abs(w.frame.width - screen.width) < 1 && abs(w.frame.height - screen.height) < 1
        }
    }
}

/// Что случилось с окнами между двумя опросами.
package enum WindowChange: Equatable, Sendable {
    /// Сдвиг без смены размера; скорость pt/с.
    case moved(id: Int, dx: Double, dy: Double, speed: Double)
    case resized(id: Int, frame: CGRect)
    /// Окно пропало (закрыто, свёрнуто, ушло в другой Space): снег осыпается.
    case vanished(id: Int, lastFrame: CGRect)
}

/// Сравнивает опросы окон и выдаёт события. Без AppKit — тестируется на списках.
/// Встряска окна: быстрые развороты туда-обратно. Второй разворот подряд (в пределах `shakeReversalWindow`) —
/// стряхивание №0, следующие — №1, №2 (доли `shakeBurstShares`). Плечо короче `shakeMinLeg` — дрожь, не встряска.
package struct ShakeDetector: Sendable {
    private struct Axis: Sendable {
        var dir: Double = 0
        var leg: Double = 0
    }
    private struct State: Sendable {
        var x = Axis(), y = Axis()
        var reversals = 0
        var lastReversal = -Double.infinity
    }
    private var states: [Int: State] = [:]

    package init() {}

    /// Окно `id` сдвинулось на (dx, dy) в момент `now`. Возвращает номер стряхивания, если оно случилось сейчас.
    package mutating func moved(id: Int, dx: Double, dy: Double, now: Double) -> Int? {
        var s = states[id] ?? State()
        if now - s.lastReversal > WinterConstants.shakeReversalWindow { s.reversals = 0 }
        let rx = Self.feed(&s.x, dx), ry = Self.feed(&s.y, dy)
        var burst: Int?
        if rx || ry {
            s.reversals += 1
            s.lastReversal = now
            let k = s.reversals - 2
            if k >= 0, k < WinterConstants.shakeBurstShares.count { burst = k }
        }
        states[id] = s
        return burst
    }

    package mutating func forget(_ id: Int) { states[id] = nil }

    /// Разворот по оси: направление сменилось, а прошлое плечо было не короче минимума.
    private static func feed(_ a: inout Axis, _ d: Double) -> Bool {
        guard abs(d) > 0.01 else { return false }
        let dir: Double = d > 0 ? 1 : -1
        if dir == a.dir || a.dir == 0 {
            a.dir = dir
            a.leg += abs(d)
            return false
        }
        let reversed = a.leg >= WinterConstants.shakeMinLeg
        a.dir = dir
        a.leg = abs(d)
        return reversed
    }
}

package struct WindowTracker: Sendable {
    package private(set) var frames: [Int: CGRect] = [:]
    private var lastTime: Double?
    /// Время последнего движения: пока окно двигается, опрос частый.
    package private(set) var lastMotion: Double = -.infinity

    package init() {}

    package mutating func update(_ windows: [WinterWindow], now: Double) -> [WindowChange] {
        let dt = lastTime.map { max(1.0 / 240, now - $0) } ?? 0
        lastTime = now
        var next: [Int: CGRect] = [:]
        var changes: [WindowChange] = []
        for w in windows where w.layer == 0 {
            next[w.id] = w.frame
            guard let old = frames[w.id], old != w.frame else { continue }
            if abs(old.width - w.frame.width) > 0.5 || abs(old.height - w.frame.height) > 0.5 {
                changes.append(.resized(id: w.id, frame: w.frame))
            } else {
                let dx = w.frame.minX - old.minX, dy = w.frame.minY - old.minY
                let speed = dt > 0 ? hypot(dx, dy) / dt : 0
                changes.append(.moved(id: w.id, dx: dx, dy: dy, speed: speed))
            }
            lastMotion = now
        }
        for (id, f) in frames where next[id] == nil {
            changes.append(.vanished(id: id, lastFrame: f))
        }
        frames = next
        return changes.sorted { $0.sortKey < $1.sortKey }
    }

    /// Частота опроса окон сейчас: в покое 4 раза в секунду, пока что-то двигается — до 60 (ТЗ 4.1).
    package func pollInterval(now: Double) -> Double {
        now - lastMotion < WinterConstants.movingHoldSeconds ? 1 / WinterConstants.movingPollHz : 1 / WinterConstants.idlePollHz
    }
}

private extension WindowChange {
    var sortKey: Int {
        switch self {
        case .moved(let id, _, _, _), .resized(let id, _), .vanished(let id, _): return id
        }
    }
}
