import XCTest
@testable import MacUtils
import MULink
import MUPCClipboard

/// Общий буфер (MOON-1): итог команды MU Link → код для сервиса буфера.
@MainActor
final class PCClipboardGlueTests: XCTestCase {
    func testErrorCodes() {
        XCTAssertNil(PCClipboardGlue.errorCode(.done))
        XCTAssertEqual(PCClipboardGlue.errorCode(.notConnected), "not-connected", "нет связи — ждать, только последнее")
        XCTAssertEqual(PCClipboardGlue.errorCode(.unsupported), "unsupported")
        XCTAssertEqual(PCClipboardGlue.errorCode(.noAnswer), "no-answer")
        XCTAssertEqual(PCClipboardGlue.errorCode(.failed("clipboard-busy")), "clipboard-busy")
    }

    /// clip-1222: ПК открыт во встроенном MU Stream (Moonlight не запущен) — это «стрим открыт».
    func testStreamOpenIncludesMUStream() {
        XCTAssertTrue(PCClipboardGlue.streamOpen(moonlight: false, builtin: true), "MU Stream")
        XCTAssertTrue(PCClipboardGlue.streamOpen(moonlight: true, builtin: false), "Moonlight")
        XCTAssertFalse(PCClipboardGlue.streamOpen(moonlight: false, builtin: false))
    }

    /// clip-1222: режим «пока открыт стрим» (по умолчанию) под MU Stream — буфер Mac опрашивается и ПК получает
    /// `clip-sync on:true` (иначе ПК свой буфер не шлёт); стрим закрыли — `clip-sync on:false`.
    func testDefaultModeUnderMUStreamTurnsSyncOnBothWays() {
        let defaults = UserDefaults(suiteName: "pc-clip-glue-\(UUID().uuidString)")!
        let service = PCClipboardService(pasteboard: SnapshotPasteboard(), defaults: defaults)
        var syncs: [Bool] = []
        service.setSync = { on, _ in syncs.append(on) }
        XCTAssertFalse(service.always, "по умолчанию — «пока открыт стрим»")

        service.update(pcReady: true, streamOpen: PCClipboardGlue.streamOpen(moonlight: false, builtin: true))
        XCTAssertTrue(service.active, "Mac → ПК: опрос буфера идёт")
        XCTAssertEqual(syncs, [true], "ПК → Mac: ПК получил clip-sync on")

        service.update(pcReady: true, streamOpen: PCClipboardGlue.streamOpen(moonlight: false, builtin: false))
        XCTAssertFalse(service.active)
        XCTAssertEqual(syncs, [true, false])
        service.stopPollingForTests()
    }
}
