import AppKit
import XCTest
@testable import MUWinter

/// Этап 7: обои. Реальные обои в тестах не меняются: установщик подменён, настоящий под тестами отказывает.
@MainActor
final class WinterWallpaperTests: XCTestCase {
    private final class FakeSetter: WinterDesktopSetter {
        var current: [String: URL] = [:]
        var sets: [(URL, String)] = []
        func current(for screen: NSScreen) -> URL? { current[screen.localizedName] ?? URL(fileURLWithPath: "/System/Library/Desktop Pictures/Original.heic") }
        func set(_ url: URL, for screen: NSScreen) throws { sets.append((url, screen.localizedName)); current[screen.localizedName] = url }
    }

    private func mean(_ img: CGImage) -> (Double, Double, Double, Double) {
        let w = 32, h = 20
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        var r = 0.0, g = 0.0, b = 0.0, v = 0.0
        var lum: [Double] = []
        for i in 0..<(w * h) {
            r += Double(p[i * 4]); g += Double(p[i * 4 + 1]); b += Double(p[i * 4 + 2])
            lum.append(0.3 * Double(p[i * 4]) + 0.59 * Double(p[i * 4 + 1]) + 0.11 * Double(p[i * 4 + 2]))
        }
        let n = Double(w * h), m = lum.reduce(0, +) / n
        v = (lum.reduce(0) { $0 + ($1 - m) * ($1 - m) } / n).squareRoot()
        return (r / n, g / n, b / n, v)
    }

    /// Восемь своих картин: разные, не пустые, детерминированные; лист превью и две картины целиком — в PNG.
    func testEightDistinctWallpapersAndContactSheet() throws {
        XCTAssertEqual(WinterWallpaper.allCases.count, 8)
        let tw = 480, th = 300, gap = 12, cols = 4
        let sheet = CGContext(data: nil, width: cols * (tw + gap) + gap, height: 2 * (th + gap) + gap, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        sheet.setFillColor(gray: 0.15, alpha: 1); sheet.fill(CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height))
        var means: [(Double, Double, Double, Double)] = []
        for (i, wp) in WinterWallpaper.allCases.enumerated() {
            let img = try XCTUnwrap(wp.render(width: tw * 2, height: th * 2))
            XCTAssertEqual(img.width, tw * 2)
            let m = mean(img)
            XCTAssertGreaterThan(m.3, 6, "\(wp) не однотонная")
            XCTAssertEqual(wp.dark, (m.0 + m.1 + m.2) / 3 < 140, "\(wp): тёмная или светлая как заявлено")
            means.append(m)
            let col = i % cols, row = i / cols
            sheet.draw(img, in: CGRect(x: gap + col * (tw + gap), y: sheet.height - (row + 1) * (th + gap), width: tw, height: th))
        }
        for i in means.indices { for j in means.indices where j > i {
            let a = means[i], b = means[j]
            XCTAssertGreaterThan(abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2) + abs(a.3 - b.3), 8, "\(WinterWallpaper.allCases[i]) и \(WinterWallpaper.allCases[j]) слишком похожи")
        } }
        let a = WinterWallpaper.aurora.render(width: 200, height: 120)!, b = WinterWallpaper.aurora.render(width: 200, height: 120)!
        XCTAssertEqual(a.dataProvider?.data as Data?, b.dataProvider?.data as Data?, "та же картинка при том же размере")
        WinterStage.write(sheet.makeImage()!, name: "winter-mac-wallpapers")
        for wp in [WinterWallpaper.nightForest, .aurora, .village, .morningAfter] {
            WinterStage.write(try XCTUnwrap(wp.render(width: 2880, height: 1800)), name: "winter-mac-wallpaper-\(wp.rawValue)")
        }
    }

    func testRenderCostAt5K() throws {
        let t0 = CACurrentMediaTime()
        _ = try XCTUnwrap(WinterWallpaper.village.render(width: 5120, height: 2880))
        let dt = CACurrentMediaTime() - t0
        print(String(format: "[wallpaper] 5K: %.2f с", dt))
        XCTAssertLessThan(dt, 20, "картина 5K рисуется в фоне за секунды")
    }

    func testApplyUsesFakeSetterAndRestoresPrevious() async throws {
        _ = NSApplication.shared
        XCTAssertTrue(WinterTestGuard.underTests)
        XCTAssertThrowsError(try SystemDesktopSetter().set(URL(fileURLWithPath: "/dev/null"), for: NSScreen.main ?? NSScreen()),
                             "настоящий установщик под тестами отказывает")
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("нет экранов") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("winter-wp-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = FakeSetter()
        let m = WinterWallpaperManager(setter: fake, folder: folder, defaults: UserDefaults(suiteName: "winter.wp.\(UUID())")!)
        let screen = NSScreen.screens[0]
        m.screens = { [screen] }
        XCTAssertFalse(m.canRestore)
        let n = await m.apply(.aurora)
        XCTAssertEqual(n, 1)
        XCTAssertEqual(m.applied, .aurora)
        XCTAssertTrue(m.canRestore)
        XCTAssertTrue(fake.sets.last!.0.path.hasPrefix(folder.path), "файл картины в своей папке")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fake.sets.last!.0.path))
        // Вторая смена не перезаписывает «прежние» своими же обоями.
        await m.apply(.village)
        XCTAssertEqual(m.restore(), 1)
        XCTAssertEqual(fake.sets.last!.0.lastPathComponent, "Original.heic", "вернулись обои, что были до «Зимы»")
        XCTAssertFalse(m.canRestore)
        XCTAssertNil(m.applied)
    }
}
