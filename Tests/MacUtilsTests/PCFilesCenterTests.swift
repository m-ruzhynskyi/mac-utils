import XCTest
@testable import MacUtils
@testable import MULink
@testable import MUPCFiles

/// MOON-4 в приложении: события MU Link → события окна прогресса. Ничего не отправляется.
@MainActor
final class PCFilesCenterTests: XCTestCase {
    func testLinkEventsMapToTransferEvents() {
        XCTAssertEqual(LinkFilesTransport.map(.preparing(index: 2)), .preparing(index: 2))
        XCTAssertEqual(LinkFilesTransport.map(.progress(bytes: 5, total: 9, index: 1)), .progress(bytes: 5, total: 9, index: 1))
        XCTAssertEqual(LinkFilesTransport.map(.waiting), .waiting)
        XCTAssertEqual(LinkFilesTransport.map(.finished(.done(names: ["a"], skipped: ["b"]))), .done(names: ["a"], skipped: ["b"]))
        XCTAssertEqual(LinkFilesTransport.map(.finished(.cancelled)), .cancelled)
        XCTAssertEqual(LinkFilesTransport.map(.finished(.unsupported)), .unsupported)
        XCTAssertEqual(LinkFilesTransport.map(.finished(.failed("no-space"))), .failed("no-space"))
        XCTAssertFalse(PCFilesCenter.transport.canSend, "под тестами связи с ПК нет — бросать некуда")
        XCTAssertFalse(PCFilesCenter.available)
    }
}
