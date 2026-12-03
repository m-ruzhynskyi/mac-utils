import Foundation
import CoreGraphics

/// Геометрия экрана для сцены: рамка в глобальных координатах CGWindowList (y вниз от верха главного экрана)
/// и высота строки меню на нём.
package struct WinterScreenGeometry: Equatable, Sendable {
    package var key: String
    package var frame: CGRect
    package var menuBarHeight: Double
    package init(key: String, frame: CGRect, menuBarHeight: Double) {
        self.key = key; self.frame = frame; self.menuBarHeight = menuBarHeight
    }
}

/// Всё, что «Зима» держит на одном экране: снег в воздухе, сугробы, осыпание, гирлянда.
/// Координаты — локальные (0,0 — левый верх экрана, y вниз), в pt. Без AppKit: шаги детерминированы.
package struct WinterScene: Sendable {
    package private(set) var geometry: WinterScreenGeometry
    package private(set) var snow: SnowField
    package internal(set) var shed: ShedField
    package private(set) var windowDrifts: [Int: Drift] = [:]
    package private(set) var dock: Drift?
    package private(set) var ground: Drift?
    /// На экране полноэкранная программа (и зима не должна быть над ней).
    package private(set) var fullscreenHere = false
    /// Снеговики, ёлки, след кома (этап 3).
    package internal(set) var decor: DecorField
    /// Гости (этап 4).
    package internal(set) var guests: GuestField
    /// Сияющие звери (этап 5).
    package internal(set) var glow: GlowField
    /// Курсор на этом экране (y вниз) — гости его обходят; nil — курсор на другом экране.
    package var cursor: CGPoint?
    /// Переднее обычное окно (у него не садятся на кнопки заголовка).
    package private(set) var frontWindowID: Int?
    private var tracker = WindowTracker()
    private var shakes = ShakeDetector()
    private var lastJerk: [Int: Double] = [:]
    /// «Расчистить снег»: момент начала и с какого наполнения убираем.
    private var clearing: (start: Double, from: [String: Double])?
    private var seedBase: Int

    package var size: CGSize { geometry.frame.size }

    package init(geometry: WinterScreenGeometry, seed: Int = 5) {
        self.geometry = geometry
        seedBase = seed
        snow = SnowField(width: geometry.frame.width, height: geometry.frame.height, seed: seed)
        shed = ShedField(seed: seed)
        decor = DecorField(seed: seed)
        guests = GuestField(seed: seed)
        glow = GlowField(seed: seed)
    }

    package mutating func setGeometry(_ g: WinterScreenGeometry) {
        guard g != geometry else { return }
        geometry = g
        snow.resize(width: g.frame.width, height: g.frame.height)
    }

    /// Все сугробы, которые сейчас надо рисовать (земля последней — поверх неё стоит Док).
    package var drifts: [Drift] {
        windowDrifts.keys.sorted().compactMap { windowDrifts[$0] }.filter { !$0.visible.isEmpty && $0.fill > 0.001 }
            + [dock, ground].compactMap { $0 }.filter { $0.fill > 0.001 }
    }

    // MARK: Поверхности

    /// Обновить кромки: окна (глобальные рамки, спереди назад), Док, правила. Возвращает true, если что-то сдвинулось
    /// или изменилось (рендеру — перерисовать).
    @discardableResult
    package mutating func updateSurfaces(windows global: [WinterWindow], dock dockInfo: WinterDockInfo, settings: WinterSettings,
                                         rules: WinterSurfaceRules, ownWindowIDs: Set<Int>, now: Double) -> Bool {
        let origin = geometry.frame.origin
        let local = global.map { w -> WinterWindow in
            var w = w
            w.frame = w.frame.offsetBy(dx: -origin.x, dy: -origin.y)
            return w
        }
        let screen = CGRect(origin: .zero, size: geometry.frame.size)
        fullscreenHere = WinterSurfaces.hasFullscreen(windows: local, screen: screen, ownPID: rules.ownPID)
        let before = drifts
        let mine = local.filter { !ownWindowIDs.contains($0.id) }
        frontWindowID = mine.first { $0.layer == 0 && $0.pid != rules.ownPID }?.id

        // События окон: сдвиг, рывок, пропажа.
        for change in tracker.update(mine, now: now) {
            switch change {
            case let .moved(id, dx, dy, speed):
                guard var d = windowDrifts[id] else { continue }
                d.move(dx: dx, dy: dy)
                let shake = shakes.moved(id: id, dx: dx, dy: dy, now: now)
                if let k = shake {
                    // Встряска: сначала падает почти всё (пласты), потом остатки.
                    if d.fill > 0.02 || d.extra.contains(where: { $0 > 0.3 }) {
                        shed.burst(from: d, share: WinterConstants.shakeBurstShares[k])
                        d.shed(keep: k == 0 ? WinterConstants.shakeKeepFirst : WinterConstants.shakeKeepNext)
                    }
                    lastJerk[id] = now
                } else if speed > WinterConstants.jerkSpeed, now - (lastJerk[id] ?? -10) > 0.3, d.fill > 0.05 {
                    lastJerk[id] = now
                    shed.burst(from: d, share: 0.4)
                    d.shed(keep: WinterConstants.jerkKeep)
                } else if speed > WinterConstants.dragSpeed {
                    d.fill *= max(0, 1 - WinterConstants.dragLossPerSecond * tracker.pollGap)
                }
                windowDrifts[id] = d
            case let .resized(id, frame):
                windowDrifts[id]?.reshape(left: frame.minX, width: frame.width, edgeY: frame.minY)
            case let .vanished(id, _):
                if let d = windowDrifts.removeValue(forKey: id), !d.visible.isEmpty, d.fill > 0.02 {
                    shed.burst(from: d, share: 1)
                }
                lastJerk[id] = nil
                shakes.forget(id)
            }
        }

        // Видимые куски кромок.
        let menuBottom = geometry.menuBarHeight
        let edges = settings.driftsOnWindows
            ? WinterSurfaces.windowEdges(windows: mine, screen: screen, menuBarBottom: menuBottom, rules: rules)
            : []
        var seen = Set<Int>()
        for e in edges {
            seen.insert(e.windowID)
            if var d = windowDrifts[e.windowID] {
                d.reshape(left: e.frame.minX, width: e.frame.width, edgeY: e.frame.minY)
                d.visible = e.visible
                windowDrifts[e.windowID] = d
            } else {
                var d = Drift(kind: .window, seed: Self.seed(for: e.windowID), left: e.frame.minX, width: e.frame.width, edgeY: e.frame.minY)
                d.visible = e.visible
                windowDrifts[e.windowID] = d
            }
        }
        // Окно есть, но кромка не видна (закрыта, у строки меню, в исключениях): сугроб помнится, но не рисуется.
        let alive = Set(mine.map(\.id))
        for id in Array(windowDrifts.keys) where !seen.contains(id) {
            if alive.contains(id) { windowDrifts[id]?.visible = [] } else { windowDrifts[id] = nil }
        }

        // Док и земля.
        let dockEdge = settings.driftOnDock ? dockInfo.driftEdge(on: geometry.frame).map { $0.offsetBy(dx: -origin.x, dy: -origin.y) } : nil
        if let f = dockEdge {
            if var d = dock {
                d.reshape(left: f.minX, width: f.width, edgeY: f.minY)
                dock = d
            } else {
                dock = Drift(kind: .dock, seed: seedBase * 3 + 19, left: f.minX, width: f.width, edgeY: f.minY)
            }
        } else {
            dock = nil
        }
        if settings.driftsOnGround {
            let dip = dockEdge.map { Span($0.minX, $0.maxX) }
            if var g = ground {
                g.reshape(left: -6, width: screen.width + 12, edgeY: screen.height)
                g.setDip(dip)
                ground = g
            } else {
                ground = Drift(kind: .ground, seed: seedBase * 5 + 29, left: -6, width: screen.width + 12, edgeY: screen.height, dip: dip)
            }
        } else {
            ground = nil
        }
        return drifts != before
    }

    /// Зерно формы сугроба окна: от номера окна, одинаковое между опросами.
    package static func seed(for windowID: Int) -> Int { (windowID % 9973) + 3 }

    package func pollInterval(now: Double) -> Double { tracker.pollInterval(now: now) }

    // MARK: Время

    /// Шаг сцены. `running == false` — пауза: снег в воздухе убран, сугробы не растут, осыпание доигрывает.
    package mutating func step(dt: Double, time: Double, settings: WinterSettings, running: Bool, calm: Bool, flakeCount: Int) {
        let wind = WinterWindState.at(time: time, settings: settings, calm: calm)
        if running {
            snow.setCount(flakeCount, settings: settings)
            snow.step(dt: dt, time: time, wind: wind, settings: settings, calm: calm)
            if settings.snowOn, clearing == nil {
                for id in Array(windowDrifts.keys) { windowDrifts[id]?.grow(dt: dt, density: settings.density) }
                dock?.grow(dt: dt, density: settings.density)
                ground?.grow(dt: dt, density: settings.density)
            }
        } else {
            snow.clear()
        }
        let ground = self.ground, dock = self.dock, h = Double(size.height)
        let landings = shed.step(dt: dt, wind: wind.speed) { x in
            // Ком падает на Док или на землю (на сугробы окон не ложится: с них он и сорвался).
            var y = ground?.top(atX: x) ?? h
            if let d = dock, x >= d.left, x <= d.right { y = min(y, d.top(atX: x)) }
            return y
        }
        if clearing == nil {
            for l in landings {
                if let d = self.dock, l.x >= d.left, l.x <= d.right, d.top(atX: l.x) <= (self.ground?.top(atX: l.x) ?? h) {
                    self.dock?.bump(atX: l.x, amount: l.amount)
                } else {
                    self.ground?.bump(atX: l.x, amount: l.amount)
                }
            }
        }
        stepClearing(time: time)
        stepDecor(dt: dt, time: time)
        if running { stepGuests(dt: dt, time: time, cursor: cursor) }
        if running || !glow.isEmpty { stepGlow(dt: dt, time: time, calm: calm) }
    }

    // MARK: «Расчистить снег»

    package mutating func clearSnow(time: Double) {
        var from: [String: Double] = [:]
        for (id, d) in windowDrifts { from["w\(id)"] = d.fill }
        if let d = dock { from["dock"] = d.fill }
        if let g = ground { from["ground"] = g.fill }
        clearing = (time, from)
        // С окон и Дока снег ссыпается сразу, землю «сметает» плавно.
        for d in windowDrifts.values where !d.visible.isEmpty && d.fill > 0.05 { shed.burst(from: d, share: 0.4) }
    }

    package var isClearing: Bool { clearing != nil }

    private mutating func stepClearing(time: Double) {
        guard let c = clearing else { return }
        let u = WinterMath.clamp((time - c.start) / WinterConstants.clearSeconds, 0, 1)
        let k = 1 - WinterMath.ease(u)
        for id in Array(windowDrifts.keys) { windowDrifts[id]?.fill = (c.from["w\(id)"] ?? 0) * k }
        dock?.fill = (c.from["dock"] ?? 0) * k
        ground?.fill = (c.from["ground"] ?? 0) * k
        if u >= 1 {
            clearing = nil
            for id in Array(windowDrifts.keys) { windowDrifts[id]?.clearExtra() }
            dock?.clearExtra()
            ground?.clearExtra()
        }
    }

    /// Пропуск времени без рендера (для снимков и тестов): сугробы дорастают так, будто прошло `seconds`.
    package mutating func advanceGrowth(seconds: Double, density: Int) {
        for id in Array(windowDrifts.keys) { windowDrifts[id]?.grow(dt: seconds, density: density) }
        dock?.grow(dt: seconds, density: density)
        ground?.grow(dt: seconds, density: density)
    }

    // MARK: Сохранение

    package var saved: WinterSavedScreen {
        WinterSavedScreen(ground: ground?.fill ?? 0, dock: dock?.fill ?? 0, decor: savedDecor.isEmpty ? nil : savedDecor)
    }

    package mutating func restore(_ s: WinterSavedScreen) {
        ground?.fill = WinterMath.clamp(s.ground, 0, 1)
        dock?.fill = WinterMath.clamp(s.dock, 0, 1)
        pendingRestore = s
    }

    /// Сохранённое наполнение, пока земли/Дока ещё нет (до первого опроса поверхностей).
    package private(set) var pendingRestore: WinterSavedScreen?

    package mutating func applyPendingRestore() {
        guard let s = pendingRestore else { return }
        if ground != nil { ground?.fill = WinterMath.clamp(s.ground, 0, 1) }
        if dock != nil { dock?.fill = WinterMath.clamp(s.dock, 0, 1) }
        if ground != nil || dock != nil {
            pendingRestore = nil
            if let d = s.decor { restoreDecor(d) }
        }
    }
}

private extension WindowTracker {
    /// Интервал между последними опросами, оценка для потерь при перетаскивании.
    var pollGap: Double { 1 / WinterConstants.movingPollHz }
}

/// Сцена на диске: `~/Library/Application Support/Mac Utils/winter.json`. Сугробы окон не сохраняются
/// (номера окон после перезапуска другие) — только земля и Док по экранам.
package struct WinterSavedScreen: Codable, Equatable, Sendable {
    package var ground: Double
    package var dock: Double
    /// Снеговики и ёлки (этап 3; в старых файлах нет).
    package var decor: [WinterSavedDecor]?
    package init(ground: Double, dock: Double, decor: [WinterSavedDecor]? = nil) { self.ground = ground; self.dock = dock; self.decor = decor }
}

package struct WinterSavedScene: Codable, Equatable, Sendable {
    package var version = 1
    package var screens: [String: WinterSavedScreen] = [:]
    package init(screens: [String: WinterSavedScreen] = [:]) { self.screens = screens }
}

package final class WinterSceneStore {
    package let url: URL
    package init(url: URL) { self.url = url }

    package static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Mac Utils", isDirectory: true).appendingPathComponent("winter.json")
    }

    package func load() -> WinterSavedScene {
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(WinterSavedScene.self, from: data), s.version == 1 else { return WinterSavedScene() }
        return s
    }

    package func save(_ s: WinterSavedScene) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        if let data = try? enc.encode(s) { try? data.write(to: url, options: .atomic) }
    }

    package func remove() { try? FileManager.default.removeItem(at: url) }
}
