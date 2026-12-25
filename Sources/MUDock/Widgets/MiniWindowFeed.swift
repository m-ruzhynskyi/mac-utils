import CoreGraphics
import Foundation
import IOSurface
import MUCore

/// Захват одного окна по плану: запуск, смена плана, повтор после сбоя. Картинке плитки и слежению нужны разные кадры — у каждого свой.
@MainActor
final class MiniWindowFeed {
    private struct Wanted: Equatable { let window: CGWindowID; let plan: MiniWindowPlan }
    private let system: MiniWindowSystem
    private let onFrame: MiniWindowSystem.Frame
    private let onStoppedByUser: @MainActor () -> Void
    private var capture: MiniWindowCapture?
    private var current: Wanted?
    private var generation = 0
    private var retryAt: TimeInterval = 0
    /// Захват этого окна остановил человек.
    private(set) var stoppedWindow: CGWindowID?

    init(system: MiniWindowSystem, onFrame: @escaping MiniWindowSystem.Frame, onStoppedByUser: @escaping @MainActor () -> Void) {
        self.system = system; self.onFrame = onFrame; self.onStoppedByUser = onStoppedByUser
    }

    /// Нужен сейчас: идёт или запускается.
    var isWanted: Bool { current != nil }
    var isRunning: Bool { capture != nil }

    func resume() { (stoppedWindow, retryAt) = (nil, 0) }
    func forget() { stoppedWindow = nil }

    func stop() {
        generation += 1
        current = nil
        let old = capture
        capture = nil
        if let old { Task { await old.stop() } }
    }

    func run(_ window: CGWindowID, _ plan: MiniWindowPlan, now: TimeInterval) {
        let wanted = Wanted(window: window, plan: plan)
        guard wanted != current else { return }
        if let old = current, old.window == window {
            current = wanted
            if let capture { Task { await capture.update(plan) } }
            return
        }
        guard now >= retryAt, stoppedWindow != window else { return }
        stop()
        current = wanted
        let mine = generation
        let frame: MiniWindowSystem.Frame = { [weak self] in if let self, mine == generation { onFrame($0, $1) } }
        let onStop: @MainActor (Bool) -> Void = { [weak self] in self?.stopped(mine, isByUser: $0) }
        Task {
            do {
                let started = try await system.capture(window, plan, frame, onStop)
                guard mine == generation else { return await started.stop() }
                capture = started
                // Пока запускали, плитку могли увеличить.
                if let next = current?.plan, next != plan { await started.update(next) }
            } catch {
                Log.window.info("Dock: мини-окно не захвачено: \(error.localizedDescription, privacy: .public)")
                stopped(mine, isByUser: false)
            }
        }
    }

    private func stopped(_ mine: Int, isByUser: Bool) {
        guard mine == generation else { return }
        if isByUser { stoppedWindow = current?.window }
        generation += 1
        capture = nil
        current = nil
        retryAt = system.now() + MiniWindowTile.retryAfter
        if isByUser { onStoppedByUser() }
    }
}
