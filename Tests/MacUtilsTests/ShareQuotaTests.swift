import XCTest
@testable import MUScreenShare

/// Дневной лимит сервера трансляций: распознавание, текст, отсутствие бесполезных повторов и экономия запросов.
@MainActor
final class ShareQuotaTests: XCTestCase {
    private func response(_ status: Int, _ headers: [String: String] = [:]) -> URLResponse {
        HTTPURLResponse(url: URL(string: "https://relay.example/room/1")!, statusCode: status, httpVersion: nil, headerFields: headers)!
    }
    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    func testLimitIsRecognizedByHeaderOnly() {
        XCTAssertEqual(ShareQuota.status(of: response(503, ["X-Relay-Error": "daily-limit"])), ShareQuota.status)
        XCTAssertEqual(ShareQuota.status(of: response(503)), 503)
        XCTAssertEqual(ShareQuota.status(of: response(500, ["x-relay-error": "daily-limit"])), 500)
        XCTAssertEqual(ShareQuota.status(of: response(101)), 101)
        XCTAssertNil(ShareQuota.status(of: nil))
    }

    func testResetIsNextUTCMidnight() {
        XCTAssertEqual(ShareQuota.resetDate(after: date("2026-12-23T14:28:00Z")), date("2026-12-24T00:00:00Z"))
        XCTAssertEqual(ShareQuota.resetDate(after: date("2026-12-31T23:59:59Z")), date("2027-01-01T00:00:00Z"))
    }

    /// Человек видит причину, а не номер ответа: и по новому серверу, и по старому (500 без заголовка).
    func testMessagesHaveNoStatusNumbers() {
        XCTAssertEqual(ScreenShare.connectionMessage(ShareQuota.status), ShareQuota.message())
        for status in [500, 502, 503, ShareQuota.status] {
            let text = ScreenShare.connectionMessage(status)
            XCTAssertFalse(text.contains("50"), text)
            XCTAssertFalse(text.isEmpty)
        }
    }

    func testViewerStopsAtOnceOnLimitButRetriesOtherFailures() {
        XCTAssertEqual(ShareViewerReconnect.onDrop(wasWatching: true, attemptsMade: 0, status: ShareQuota.status), .end)
        XCTAssertEqual(ShareViewerReconnect.onDrop(wasWatching: true, attemptsMade: 0, status: 503), .reconnect(attempt: 1, delay: 1))
        XCTAssertNil(ShareViewerReconnect.onDrop(wasWatching: false, attemptsMade: 0, status: ShareQuota.status))
        XCTAssertEqual(ShareViewerEnding.onFailure(status: ShareQuota.status), .dailyLimit)
        XCTAssertEqual(ShareViewerEnding.onFailure(status: 500), .serverDown)
        XCTAssertEqual(ShareViewerEnding.dailyLimit.detail(name: "Саша"), ShareQuota.message())
    }

    func testStatusPollIsPausedAfterServerRefusal() {
        XCTAssertEqual(ShareQuota.statusPause(status: ShareQuota.status), 600)
        XCTAssertEqual(ShareQuota.statusPause(status: 500), 60)
        XCTAssertEqual(ShareQuota.statusPause(status: 429), 60)
        XCTAssertNil(ShareQuota.statusPause(status: 200))
        XCTAssertGreaterThanOrEqual(ShareHistory.visiblePollInterval, 30)
    }

    // MARK: Склейка звука

    private func packet(_ value: UInt8, samples: Int = 480) -> Data { Data([ShareProtocol.audio]) + Data(repeating: value, count: samples * 2) }

    /// 20 мс от ScreenCaptureKit: вдвое меньше сообщений, ни один сэмпл не потерян, порядок сохранён.
    func testJoinsWithoutLosingSamples() {
        let joiner = ShareAudioJoiner()
        var out: [Data] = []
        for i in 0..<50 { if let joined = joiner.add(packet(UInt8(i)), now: Double(i) * 0.02) { out.append(joined) } }
        XCTAssertEqual(out.count, 25)
        XCTAssertTrue(out.allSatisfy { $0.first == ShareProtocol.audio && $0.count == 1 + 1920 })
        XCTAssertEqual(out.flatMap { [$0[1], $0[1 + 960]] }, (0..<50).map { UInt8($0) })
    }

    func testRemainderAfterPauseIsDropped() {
        let joiner = ShareAudioJoiner()
        XCTAssertNil(joiner.add(packet(1), now: 0))
        XCTAssertNil(joiner.add(packet(2), now: 5), "старый остаток отброшен")
        XCTAssertEqual(joiner.add(packet(3), now: 5.02)?[1], 2)
    }

    func testBigPacketGoesAtOnce() {
        let big = packet(7, samples: 2400)
        XCTAssertEqual(ShareAudioJoiner().add(big, now: 0), big)
    }
}
