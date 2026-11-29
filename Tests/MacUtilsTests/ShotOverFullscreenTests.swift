import AppKit
import XCTest
@testable import MacUtils
@testable import MUCore
@testable import MUScreenshot

/// Проверка 3576127: снимок в полноэкранном Moonlight — на секунду мелькал рабочий стол Mac. Причина: оверлей показывался
/// и Mac Utils (фоновое приложение) активировалась — система уводила с полноэкранного Space на рабочий стол, а при
/// закрытии возвращала. Теперь кадр снимается до показа, оверлей — неактивирующая панель на текущем Space, без активации.
@MainActor
final class ShotOverFullscreenTests: XCTestCase {
    private final class Box { var events: [String] = [] }

    private func image() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    private func screen() throws -> NSScreen {
        guard let screen = NSScreen.screens.first else { throw XCTSkip("нет экрана") }
        return screen
    }

    /// Окно оверлея: неактивирующая панель, на всех Space и рядом с полноэкранным окном, не прячется у неактивного приложения.
    func testOverlayIsNonActivatingPanelOverFullScreenSpace() throws {
        let window = CaptureWindow.make(shot: ScreenShot(screen: try screen(), image: try image()), snapFrames: [], mode: .edit)
        XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel), "ключевой без активации Mac Utils")
        XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces), "на текущем Space, не уводит на свой")
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenAuxiliary), "рядом с полноэкранным окном Moonlight")
        XCTAssertFalse(window.collectionBehavior.contains(.moveToActiveSpace))
        XCTAssertFalse(window.hidesOnDeactivate, "Mac Utils неактивна — оверлей не прячется")
        XCTAssertFalse(window.becomesKeyOnlyIfNeeded, "клавиши и выделение — сразу ему")
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertGreaterThanOrEqual(window.level.rawValue, NSWindow.Level.screenSaver.rawValue, "над окном Moonlight")
    }

    /// Вход → выход: кадр снимается до показа оверлея; ни вход, ни выход не активируют Mac Utils;
    /// пока оверлей открыт, перехват Moonlight пропускает клавиши к нему (Moonlight остаётся впереди).
    func testEnterCapturesBeforeOverlayAndNeverActivates() async throws {
        let service = ScreenshotService.shared
        let shot = ScreenShot(screen: try screen(), image: try image())
        let box = Box()
        let savedGrab = service.grab, savedMay = service.mayCapture
        defer {
            service.close()
            service.grab = savedGrab
            service.mayCapture = savedMay
        }
        service.mayCapture = { true }
        service.grab = { _ in
            box.events.append(service.isOverlayOpen ? "захват при открытом оверлее" : "захват")
            return [shot]
        }
        let activations = ScreenOutput.suppressedActivations

        XCTAssertTrue(service.start(.edit))
        XCTAssertFalse(service.isOverlayOpen, "до захвата оверлея нет")
        for _ in 0..<200 where !service.isOverlayOpen { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(box.events, ["захват"], "захват — до показа")
        XCTAssertTrue(service.isOverlayOpen)
        XCTAssertTrue(MoonlightKeysGlue.bypass(), "клавиши — оверлею, не в стрим")
        XCTAssertEqual(ScreenOutput.suppressedActivations, activations, "вход без активации Mac Utils")

        service.close()
        XCTAssertFalse(service.isOverlayOpen)
        XCTAssertFalse(MoonlightKeysGlue.bypass())
        XCTAssertEqual(ScreenOutput.suppressedActivations, activations, "выход без активации")
    }

    /// Сторож: в снимке нет активации приложения — она и уводила с полноэкранного Space (и в ветке «оверлей уже открыт —
    /// поднять его», которую под тестами не пройти: невыведенные окна `ShotGate` считает зависшими).
    func testScreenshotServiceNeverActivatesApp() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/MUScreenshot")
        for name in ["ScreenshotService.swift", "CaptureView.swift"] {
            let text = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            XCTAssertFalse(text.contains("activateApp("), "\(name): активация Mac Utils при снимке")
        }
    }
}
