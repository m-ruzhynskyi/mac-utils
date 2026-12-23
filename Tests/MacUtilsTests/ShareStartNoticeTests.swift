import XCTest
@testable import MacUtils
@testable import MUCore
@testable import MUScreenShare

/// «Саша показывает экран»: о ком и когда сообщаем.
@MainActor
final class ShareStartNoticeTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private let sasha = "4829173056", marko = "4829173057"

    func testFirstPollIsOnlyBaseline() {
        var watch = ShareStartWatch()
        XCTAssertEqual(watch.update(live: [sasha], now: start), [])
        XCTAssertEqual(watch.update(live: [sasha, marko], now: start + 60), [marko])
        XCTAssertEqual(watch.update(live: [sasha, marko], now: start + 120), [], "один раз за трансляцию")
    }

    /// Ведущий потерял связь и вернулся — не новая трансляция; вернулся через несколько минут — новая.
    func testShortDropIsNotNewBroadcast() {
        var watch = ShareStartWatch()
        _ = watch.update(live: [], now: start)
        XCTAssertEqual(watch.update(live: [sasha], now: start + 60), [sasha])
        XCTAssertEqual(watch.update(live: [], now: start + 120), [])
        XCTAssertEqual(watch.update(live: [sasha], now: start + 180), [])
        for minute in 4...7 { _ = watch.update(live: [], now: start + Double(minute) * 60) }
        XCTAssertEqual(watch.update(live: [sasha], now: start + 480), [sasha])
    }

    /// Один опрос попал на обрыв (relay ждёт ведущего 45 с): следующий видит того же человека — второго уведомления нет.
    func testGapCoversTwoPolls() {
        XCTAssertGreaterThanOrEqual(ShareStartWatch.gap, 2 * (ShareStartNotice.pollInterval + 10), "с допуском таймера")
    }

    /// Mac спал час: тот, кто был в эфире до сна, снова считается начавшим — это честно, прошёл час.
    func testLongSleepAnnouncesAgain() {
        var watch = ShareStartWatch()
        _ = watch.update(live: [sasha], now: start)
        XCTAssertEqual(watch.update(live: [sasha], now: start + 3600), [sasha])
    }

    func testMutedAndWatchedAreSkipped() {
        var muted = ShareHistory.Entry(id: marko, name: "Марко", lastSeen: start)
        muted.startMuted = true
        let entries = [ShareHistory.Entry(id: sasha, name: "Саша", lastSeen: start), muted]
        XCTAssertEqual(ShareStartNotice.toAnnounce([sasha, marko, "1111111111"], entries: entries, watching: nil), [.init(id: sasha, name: "Саша")])
        XCTAssertEqual(ShareStartNotice.toAnnounce([sasha], entries: entries, watching: sasha), [])
    }

    /// Старая история без поля читается, «Больше не сообщать» переживает сохранение.
    func testMutedFieldIsOptional() throws {
        let old = #"[{"id":"4829173056","name":"Саша","lastSeen":0,"trusted":false,"incomingOnly":false}]"#
        var entry = try XCTUnwrap(ShareHistory.decodeEntries(Data(old.utf8)).first)
        XCTAssertFalse(entry.isMuted)
        entry.startMuted = true
        XCTAssertEqual(ShareHistory.decodeEntries(try JSONEncoder().encode([entry])).first?.isMuted, true)
    }
}
