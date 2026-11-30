import AppKit
import XCTest
@testable import MUPCStatus

/// Подпись рядом со значком ПК: без заливки, цвет только в значке.
@MainActor
final class PCStatusBarTitleTests: XCTestCase {
    func testPlainMenuBarTextWithColouredGlyphOnly() throws {
        let cases: [(PCStatusItemExtra.Tone, String?, NSColor?, NSColor)] = [
            (.alert, "bolt.slash.fill", .systemRed, .labelColor),
            (.warning, "clock.fill", .systemOrange, .labelColor),
            (.muted, "bolt.fill", .secondaryLabelColor, .secondaryLabelColor),
            (.plain, nil, nil, .labelColor),
        ]
        for (tone, symbol, color, textColor) in cases {
            XCTAssertEqual(PCStatusItem.glyph(tone)?.symbol, symbol)
            XCTAssertEqual(PCStatusItem.glyph(tone)?.color, color)
            let title = PCStatusItem.title("нет 35 мин", tone: tone)
            XCTAssertTrue(title.string.hasSuffix("нет 35 мин"))
            var attachments = 0
            title.enumerateAttributes(in: NSRange(location: 0, length: title.length)) { attributes, _, _ in
                XCTAssertNil(attributes[.backgroundColor], "без заливки")
                if attributes[.attachment] != nil { attachments += 1; return }
                XCTAssertEqual(attributes[.foregroundColor] as? NSColor, textColor)
                XCTAssertEqual((attributes[.font] as? NSFont)?.pointSize, NSFont.menuBarFont(ofSize: 0).pointSize, "размер строки меню")
            }
            XCTAssertEqual(attachments, symbol == nil ? 0 : 1)
        }
    }

    func testButtonTitleFollowsExtra() {
        let button = NSButton(frame: .zero)
        XCTAssertTrue(PCStatusItem.show(PCStatusItemExtra(text: "свет —", tone: .muted, accessibility: "x"), on: button))
        XCTAssertTrue(button.attributedTitle.string.hasSuffix("свет —"))
        XCTAssertFalse(PCStatusItem.show(PCStatusItemExtra(text: nil, accessibility: "x"), on: button))
        XCTAssertEqual(button.title, "")
        XCTAssertFalse(PCStatusItem.show(nil, on: button))
    }
}

/// Снимки значка ПК с подписью — тот же код, что у настоящей кнопки, но в окне за пределами экрана; в строке меню
/// ничего не появляется. Только с `MU_BAR_SNAPSHOTS=<папка>`.
@MainActor
final class PCStatusBarSnapshotTests: XCTestCase {
    func testWriteSnapshots() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MU_BAR_SNAPSHOTS"] else { throw XCTSkip("MU_BAR_SNAPSHOTS не задан") }
        let prefix = environment["MU_BAR_SNAPSHOTS_PREFIX"] ?? "final"
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let states: [(String, PCStatusItemExtra)] = [
            ("off", PCStatusItemExtra(text: "нет 35 мин", tone: .alert, accessibility: "")),
            ("soon", PCStatusItemExtra(text: "через 30 мин", tone: .warning, accessibility: "")),
            ("unknown", PCStatusItemExtra(text: "свет —", tone: .muted, accessibility: "")),
            ("plain", PCStatusItemExtra(text: "3 ч 12 мин", tone: .plain, accessibility: "")),
        ]
        for (name, extra) in states {
            // Одна кнопка на обе темы: цвета значка и текста должны пересчитываться сами, как в строке меню.
            let bar = BarView(extra)
            let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: bar.frame.width, height: bar.frame.height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.contentView = bar
            window.orderBack(nil)
            defer { window.contentView = nil; window.close() }
            for dark in [false, true] {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                bar.needsDisplay = true
                bar.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                let scale: CGFloat = 3, size = bar.bounds.size
                let bitmap = try XCTUnwrap(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                bitmap.size = size
                bar.cacheDisplay(in: bar.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: folder.appendingPathComponent("\(prefix)-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }

    /// Полоска строки меню: значок ПК с подписью и два системных значка для сравнения.
    private final class BarView: NSView {
        init(_ extra: PCStatusItemExtra) {
            super.init(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
            let button = NSButton(frame: .zero)
            button.isBordered = false
            let dot = PCStatusItem.decorate(button)
            // Строка меню сама красит и увеличивает шаблонный значок; обычной кнопке это нужно задать.
            button.symbolConfiguration = .init(pointSize: 15, weight: .regular)
            button.contentTintColor = .labelColor
            dot.color = PCStatusItem.dotColor(.gone)
            PCStatusItem.show(extra, on: button)
            button.sizeToFit()
            button.frame = NSRect(x: 8, y: 0, width: button.frame.width + 6, height: 24)
            addSubview(button)
            var x = button.frame.maxX + 14
            for name in ["wifi", "battery.75percent"] {
                let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)!
                    .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))!
                let view = NSImageView(image: image)
                view.contentTintColor = .labelColor
                view.frame = NSRect(x: x, y: 0, width: image.size.width, height: 24)
                addSubview(view)
                x += image.size.width + 16
            }
        }
        required init?(coder: NSCoder) { nil }
        override func draw(_ dirty: NSRect) {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            (dark ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 0.94, alpha: 1)).setFill()
            bounds.fill()
        }
    }
}
