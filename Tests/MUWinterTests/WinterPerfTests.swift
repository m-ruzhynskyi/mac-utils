import CoreGraphics
import Darwin
import QuartzCore
import XCTest
@testable import MUWinter

/// Замер стоимости кадра в нашем процессе: шаг сцены + обновление слоёв + commit Core Animation (без окна на экране).
/// Нагрузку WindowServer этот тест не видит — её даёт только живая проверка (см. .audit/winter-perf.md).
final class WinterPerfTests: XCTestCase {
    static func threadCPU() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }

    static func residentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
    }

    struct Result { var profile: WinterPerformance; var flakes: Int; var msPerFrame: Double; var cpuPercent: Double; var memMB: Double }

    func measure(_ profile: WinterPerformance, frames: Int = 240, setup: ((inout WinterScene, Double) -> Void)? = nil) -> Result {
        var s = WinterSettings()
        s.enabled = true
        s.performance = profile
        let mem0 = Self.residentMB()
        var scene = WinterStage.scene(settings: s, minutes: 15)
        let renderer = WinterLayerRenderer(dark: true, scale: 2)
        let count = SnowField.target(width: WinterStage.size.width, height: WinterStage.size.height, settings: s)
        let garland = Garland(width: WinterStage.size.width, y0: WinterStage.menuBar, settings: s, calm: false)
        let dt = 1.0 / Double(profile.frameRate)
        var t = 10.0
        setup?(&scene, t)
        // Прогрев: пулы слоёв и битмапы сугробов создаются один раз.
        for _ in 0..<10 {
            t += dt
            scene.step(dt: dt, time: t, settings: s, running: true, calm: false, flakeCount: count)
            renderer.render(scene: scene, garland: garland, time: t, gust: 0.3, calm: false, drawSnow: true)
            CATransaction.flush()
        }
        let c0 = Self.threadCPU()
        for i in 0..<frames {
            t += dt
            scene.step(dt: dt, time: t, settings: s, running: true, calm: false, flakeCount: count)
            // Окна опрашиваются 4 раза в секунду.
            if i % max(1, profile.frameRate / 4) == 0 {
                scene.updateSurfaces(windows: WinterStage.windows, dock: WinterDockInfo(frame: WinterStage.dock), settings: s,
                                     rules: WinterSurfaceRules(ownPID: 1), ownWindowIDs: [], now: t)
            }
            let wind = WinterWindState.at(time: t, settings: s, calm: false)
            renderer.render(scene: scene, garland: garland, time: t, gust: wind.gust, calm: false, drawSnow: true)
            CATransaction.flush()
        }
        let cpu = Self.threadCPU() - c0
        let ms = cpu / Double(frames) * 1000
        return Result(profile: profile, flakes: count, msPerFrame: ms, cpuPercent: ms * Double(profile.frameRate) / 10,
                      memMB: max(0, Self.residentMB() - mem0))
    }

    func testFrameCostWithinBudget() {
        var lines: [String] = []
        for p in WinterPerformance.allCases {
            let r = measure(p)
            let line = String(format: "%@: %d снежинок, %.3f мс/кадр, ~%.1f%% CPU при %d к/с, +%.0f МБ", p.title, r.flakes, r.msPerFrame,
                              r.cpuPercent, p.frameRate, r.memMB)
            lines.append(line)
            print("[winter-perf] " + line)
        }
        if let out = ProcessInfo.processInfo.environment["MU_WINTER_PERF_OUT"] {
            try? (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
        // Грубая граница, чтобы заметить регресс (бюджет ТЗ — 6 % CPU на «Балансе» вместе с WindowServer).
        let balance = measure(.balance, frames: 120)
        XCTAssertLessThan(balance.msPerFrame, 4, "кадр «Баланса» в нашем процессе стал дорогим")
    }

    /// Этап 4–5: тот же кадр с тремя гостями и сияющим зверем (олень идёт, искры, следы, отсвет).
    func testFrameCostWithGuestsAndGlow() {
        var lines: [String] = []
        let t0 = CFAbsoluteTimeGetCurrent()
        GlowPainter.prewarm(.deer, dark: true)
        let deerBuild = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        let t1 = CFAbsoluteTimeGetCurrent()
        GlowPainter.prewarm(.fox, dark: true); GlowPainter.prewarm(.owl, dark: true)
        let restBuild = (CFAbsoluteTimeGetCurrent() - t1) * 1000
        lines.append(String(format: "подготовка частей света (один раз на тему): олень %.0f мс, лиса+сова %.0f мс", deerBuild, restBuild))
        for p in WinterPerformance.allCases {
            let r = measure(p, frames: 240) { scene, t in
                scene.spawnGuest(.penguin, time: t - 20)
                scene.spawnGuest(.bullfinches, time: t - 20)
                scene.summonGlow(.deer, time: t - 2)
            }
            lines.append(String(format: "%@ + 3 гостя + олень: %.3f мс/кадр, ~%.1f%% CPU при %d к/с, +%.0f МБ", p.title, r.msPerFrame, r.cpuPercent, p.frameRate, r.memMB))
        }
        for l in lines { print("[winter-perf] " + l) }
        if let out = ProcessInfo.processInfo.environment["MU_WINTER_PERF_OUT"] {
            try? (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
        let balance = measure(.balance, frames: 120) { scene, t in scene.summonGlow(.deer, time: t - 2) }
        XCTAssertLessThan(balance.msPerFrame, 6, "кадр «Баланса» со зверем стал дорогим")
    }
}
