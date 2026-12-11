import AppKit
import SwiftUI
import XCTest
@testable import MacUtils
@testable import MUCopilot
import MUCore
import MUDesign
@testable import MUHiddenScreen
import MUL10n
@testable import MUScreenShare

/// Этап 5 языков: «Скрытый экран», подсказчик и запрос трансляции экрана на украинском и английском. Только с `MU_SNAPSHOTS=<папка>`.
@MainActor
final class CallsLanguageSnapshotTests: XCTestCase {
    private var directory: URL!
    private var suite: UserDefaults!
    private let suiteName = "mac-utils.ui-snapshots-calls-language"

    override func setUpWithError() throws {
        guard let path = ProcessInfo.processInfo.environment["MU_SNAPSHOTS"], !path.isEmpty else {
            throw XCTSkip("Задайте MU_SNAPSHOTS=<папка>, чтобы снять интерфейс")
        }
        directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        _ = NSApplication.shared
    }

    override func tearDown() { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

    private func render<V: View>(_ view: V, size: NSSize, name: String, dark: Bool) throws {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).defaultAppStorage(suite)
            .environment(\.controlActiveState, .key))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        host.layoutSubtreeIfNeeded()
        defer { window.contentView = nil; window.close() }
        let cache = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: cache)
        let final = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: cache.pixelsWide, pixelsHigh: cache.pixelsHigh,
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: final))
        let rect = NSRect(x: 0, y: 0, width: CGFloat(cache.pixelsWide), height: CGFloat(cache.pixelsHigh))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        appearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            rect.fill()
        }
        cache.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        let png = try XCTUnwrap(final.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 500)
        try png.write(to: directory.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
    }

    private func both<V: View>(_ name: String, size: NSSize, _ view: () -> V) throws {
        for dark in [false, true] { try render(view(), size: size, name: name, dark: dark) }
    }

    private struct DemoAI: CopilotAIClient {
        func stream(prompt: String, system: String, images: [Data], profile: CopilotAIProfile) -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { c in c.finish() }
        }
    }

    @MainActor private final class DemoListener: CopilotListening {
        var onFailure: (@MainActor (String) -> Void)?
        func start(language: String?, reactToPauses: Bool, onUtterance: @escaping @MainActor (Utterance) -> Void) throws {}
        func stop() {}
    }

    func testCallsLanguages() throws {
        let saved = MUL10n.language
        defer { MUL10n.language = saved }
        for language in [AppLanguage.uk, .en] {
            MUL10n.language = language
            let tag = language.code
            let checks = PreCallRules.all(dockAutohide: true, notifications: .on(apps: ["Claude", "ChatGPT"]),
                                          output: .builtInSpeakers, mainDisplayName: "MacBook")
            try both("hs-page-\(tag)", size: NSSize(width: 760, height: 980)) {
                HiddenScreenPage(controller: StubHiddenScreenController(.demo), checks: checks)
            }
            try both("hs-strip-\(tag)", size: NSSize(width: 520, height: 30)) {
                MirrorStripView(store: HiddenScreenStore(StubHiddenScreenController(.demo)))
            }
            try both("copilot-page-\(tag)", size: NSSize(width: 760, height: 1300)) { CopilotPage(demo: true, demoProvider: .codex) }
            let session = CopilotSession(ai: DemoAI(), listener: DemoListener(), settings: { CopilotSettings() }, log: { _ in })
            try both("copilot-strip-\(tag)", size: NSSize(width: 560, height: 40)) { CopilotPanelView(session: session, placement: .underCamera).padding(6) }
            let prompt = ShareDecision.Prompt(kind: .normal, allowAlways: true, notes: [])
            try both("share-request-\(tag)", size: NSSize(width: 380, height: 260)) {
                ShareRequestCard(name: "Alex", viewer: "viewer-1", fingerprint: "AB12 CD34", prompt: prompt, moreCount: 3) { _ in }.padding(8)
            }
        }
    }
}
