import AppKit
import XCTest
@testable import MUWinter

/// Этап 6: звук. Ничего не воспроизводится: синтезатор считается в буфер, вывод в контроллере — тихий.
@MainActor
final class WinterSoundTests: XCTestCase {
    private final class NoWindows: WinterWindowSource { func windows() -> [WinterWindow] { [] } }
    private final class NoDock: WinterDockSource { func dock() -> WinterDockInfo { WinterDockInfo(frame: nil) } }

    private func render(_ synth: WinterSynth, seconds: Double, _ mix: WinterSoundMix) -> [Float] {
        let n = Int(seconds * synth.sampleRate)
        var out = [Float](repeating: 0, count: n)
        out.withUnsafeMutableBufferPointer { p in
            var i = 0
            while i < n {
                let k = min(512, n - i)
                synth.render(p.baseAddress! + i, frames: k, target: mix)
                i += k
            }
        }
        return out
    }

    private func rms(_ x: ArraySlice<Float>) -> Double {
        (x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, x.count))).squareRoot()
    }

    func testCatalogIsCC0WithSource() {
        XCTAssertEqual(Set(WinterSoundCatalog.all.map(\.id)), ["wind", "crunch", "fire"])
        for s in WinterSoundCatalog.all {
            XCTAssertEqual(s.license, "CC0-1.0", s.id)
            XCTAssertFalse(s.source.isEmpty, s.id)
        }
    }

    func testSoundOffByDefaultAndPresetsDoNotTurnItOn() {
        let d = WinterSettings()
        XCTAssertFalse(d.soundOn)
        XCTAssertEqual([d.soundWind, d.soundCrunch, d.soundFire], [2, 2, 3])
        for p in WinterAtmosphere.allCases {
            var s = WinterSettings()
            p.apply(to: &s)
            XCTAssertFalse(s.soundOn, "\(p) не включает звук")
        }
        var b = WinterSettings()
        WinterAtmosphere.blizzard.apply(to: &b)
        XCTAssertEqual(b.soundWind, 5, "в метель громче ветер")
        let old = try? JSONDecoder().decode(WinterSettings.self, from: Data(#"{"soundOn":true,"soundWind":9,"soundFire":-2}"#.utf8))
        XCTAssertEqual(old?.soundWind, 5)
        XCTAssertEqual(old?.soundFire, 0)
        XCTAssertEqual(old?.soundCrunch, 2)
    }

    func testSilenceWhenMasterOrLevelsAreZero() {
        let a = render(WinterSynth(sampleRate: 48000), seconds: 0.5, WinterSoundMix(master: 0, wind: 1, crunch: 1, fire: 1, gust: 1, crunchRate: 10))
        XCTAssertEqual(a.map { abs($0) }.max() ?? 1, 0, accuracy: 1e-6)
        let b = render(WinterSynth(sampleRate: 48000), seconds: 0.5, WinterSoundMix(master: 1))
        XCTAssertEqual(b.map { abs($0) }.max() ?? 1, 0, accuracy: 1e-6)
    }

    func testWindFollowsGustAndStaysBounded() {
        let calm = render(WinterSynth(sampleRate: 48000), seconds: 3, WinterSoundMix(master: 1, wind: 1, gust: 0))
        let gusty = render(WinterSynth(sampleRate: 48000), seconds: 3, WinterSoundMix(master: 1, wind: 1, gust: 1))
        let quiet = rms(calm[96000...]), loud = rms(gusty[96000...])
        XCTAssertGreaterThan(quiet, 0.002, "ветер слышен и в затишье")
        XCTAssertGreaterThan(loud, quiet * 1.6, "в порыв громче")
        for x in gusty { XCTAssertTrue(x.isFinite && abs(x) <= 0.5) }
    }

    func testFireCracklesAndCrunchNeedsActivity() {
        let synth = WinterSynth(sampleRate: 48000)
        let fire = render(synth, seconds: 3, WinterSoundMix(master: 1, fire: 1))
        let tail = fire[48000...]
        let peak = Double(tail.map { abs($0) }.max() ?? 0)
        XCTAssertGreaterThan(peak, rms(tail) * 4, "треск — короткие пики над гулом")

        let idle = render(WinterSynth(sampleRate: 48000), seconds: 1.5, WinterSoundMix(master: 1, crunch: 1, crunchRate: 0))
        XCTAssertEqual(idle.map { abs($0) }.max() ?? 1, 0, accuracy: 1e-6, "ком не катят — хруста нет")
        let s2 = WinterSynth(sampleRate: 48000)
        let rolling = render(s2, seconds: 1.5, WinterSoundMix(master: 1, crunch: 1, crunchRate: 12))
        XCTAssertGreaterThan(rms(rolling[24000...]), 0.003, "катят ком — хрустит")
    }

    func testDeterministicBySeed() {
        let m = WinterSoundMix(master: 1, wind: 0.6, crunch: 0.6, fire: 0.6, gust: 0.5, crunchRate: 6)
        XCTAssertEqual(render(WinterSynth(sampleRate: 44100, seed: 7), seconds: 0.3, m), render(WinterSynth(sampleRate: 44100, seed: 7), seconds: 0.3, m))
    }

    /// Синтез в реальном времени дешёвый: секунда звука считается за миллисекунды.
    func testSynthCost() {
        let synth = WinterSynth(sampleRate: 48000)
        let m = WinterSoundMix(master: 1, wind: 1, crunch: 1, fire: 1, gust: 0.7, crunchRate: 12)
        _ = render(synth, seconds: 0.5, m)
        let t0 = WinterPerfTests.threadCPU()
        _ = render(synth, seconds: 5, m)
        let perSecond = (WinterPerfTests.threadCPU() - t0) / 5 * 1000
        print(String(format: "[sound] синтез: %.2f мс CPU на 1 с звука (%.2f %%)", perSecond, perSecond / 10))
        if let path = ProcessInfo.processInfo.environment["MU_WINTER_PERF_OUT"] {
            let line = String(format: "звук (ветер+хруст+камин, всё на максимуме): %.2f мс CPU на 1 с звука, ~%.2f %% одного ядра\n", perSecond, perSecond / 10)
            if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile() }
            else { try? line.write(toFile: path, atomically: true, encoding: .utf8) }
        }
        // Тесты собираются без оптимизаций (~35 мс); в сборке приложения (-O) — ~2 мс, 0.2 % ядра. Запас — под медленный CI.
        XCTAssertLessThan(perSecond, 150, "даже без оптимизаций меньше 15 % ядра")
    }

    func testControllerNeverPlaysUnderTestsAndFollowsRules() throws {
        _ = NSApplication.shared
        XCTAssertTrue(WinterTestGuard.underTests)
        XCTAssertFalse(WinterEngineOutput().start(bridge: WinterSoundBridge()), "настоящий вывод под тестами не стартует")

        let c = WinterController(store: WinterSettingsStore(defaults: UserDefaults(suiteName: "winter.sound.\(UUID())")!),
                                 sceneStore: WinterSceneStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("winter-sound-\(UUID()).json")))
        let out = try XCTUnwrap(c.audioOutput as? SilentAudioOutput, "под тестами вывод тихий")
        var call = false
        c.callDetector = { call }
        c.windowSource = NoWindows()
        c.dockSource = NoDock()
        c.screenSource = { [] }  // без окон на настоящих экранах: правила звука от оверлеев не зависят
        c.update { $0.pauseApps = [] }
        c.setEnabled(true)
        defer { c.setEnabled(false) }
        guard c.state.isRunning else { throw XCTSkip("зима на паузе по условиям машины: \(c.state)") }
        XCTAssertFalse(out.isRunning, "по умолчанию звук выключен")
        c.update { $0.soundOn = true }
        XCTAssertTrue(out.isRunning)
        XCTAssertEqual(out.starts, 1)
        c.update { $0.paused = true }
        XCTAssertFalse(c.soundWanted, "на паузе молчит")
        c.update { $0.paused = false }
        XCTAssertTrue(c.soundWanted)
        call = true
        c.sync()
        XCTAssertFalse(c.soundWanted, "на созвоне молчит")
        call = false
        c.sync()
        XCTAssertTrue(out.isRunning)
        c.setEnabled(false)
        XCTAssertFalse(out.isRunning, "зиму выключили — вывод остановлен сразу")
    }
}
