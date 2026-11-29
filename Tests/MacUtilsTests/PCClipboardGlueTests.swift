import XCTest
@testable import MacUtils
import MULink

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
}
