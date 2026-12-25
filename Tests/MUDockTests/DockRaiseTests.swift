import CoreGraphics
import XCTest
@testable import MUDock

/// Подъём окна при отказах системы: закрытых функций нет, они врут об успехе, программа не отвечает, клик устарел.
@MainActor
final class DockRaiseTests: XCTestCase {
    private final class Fake {
        var bringWorks = true, bringAnswers = true, activateWorks = true
        var isFront = false, isButtonDown = false, postAnswers = true
        /// Ответы программы по очереди; последний повторяется.
        var focus: [DockRaise.Focus] = [.target]
        /// После скольких событий окно получает фокус; nil — никогда.
        var focusAfterPosts: Int?
        var activated = 0, posted = 0, paused = 0
        var onPause: () -> Void = {}
    }

    private func raise(_ fake: Fake, mayPost: Bool = true) -> DockRaise {
        DockRaise(main: {},
                  bring: { if fake.bringWorks { fake.isFront = true }; return fake.bringAnswers },
                  activate: { fake.activated += 1; if fake.activateWorks { fake.isFront = true } },
                  isFront: { fake.isFront },
                  focus: {
                      if let need = fake.focusAfterPosts, fake.posted >= need { return .target }
                      return fake.focus.count > 1 ? fake.focus.removeFirst() : fake.focus[0]
                  },
                  isButtonDown: { fake.isButtonDown },
                  postKey: { fake.posted += 1; return fake.postAnswers },
                  mayPost: mayPost,
                  pause: { _ in fake.paused += 1; fake.onPause(); await Task.yield() })
    }

    func testUsualWay() async {
        let fake = Fake()
        let outcome = await raise(fake).run()
        XCTAssertEqual(outcome, DockRaise.Outcome(isFront: true, isCancelled: false, way: "one-window", focus: "main"))
        XCTAssertEqual([fake.activated, fake.posted], [0, 0])
    }

    func testFalseSuccessFallsBackToActivation() async {
        let fake = Fake()
        fake.bringWorks = false
        let outcome = await raise(fake).run()
        XCTAssertTrue(outcome.isFront)
        XCTAssertEqual(fake.activated, 1, "SkyLight ответил успехом, но программа не вышла вперёд")
    }

    func testMissingFunctionActivatesAtOnce() async {
        let fake = Fake()
        (fake.bringWorks, fake.bringAnswers) = (false, false)
        let outcome = await raise(fake).run()
        XCTAssertTrue(outcome.isFront)
        XCTAssertEqual([fake.activated, fake.paused], [1, 0])
    }

    func testFailureIsReportedAsFailure() async {
        let fake = Fake()
        (fake.bringWorks, fake.activateWorks) = (false, false)
        fake.focus = [.other]
        let outcome = await raise(fake).run()
        XCTAssertFalse(outcome.isFront)
        XCTAssertEqual(fake.posted, 0, "программа не впереди — событие не нужно")
    }

    func testEventOnlyWhenAnotherWindowIsFocused() async {
        let fake = Fake()
        (fake.focus, fake.focusAfterPosts) = ([.other], 1)
        let outcome = await raise(fake).run()
        XCTAssertEqual(outcome.focus, "event")
        XCTAssertEqual(fake.posted, 1)
    }

    func testNoEventWhenFocusCannotBeChecked() async {
        let fake = Fake()
        fake.focus = [.unknown]
        let outcome = await raise(fake).run()
        XCTAssertEqual(outcome.focus, "unknown")
        XCTAssertEqual(fake.posted, 0)
        XCTAssertTrue(outcome.isFront)
    }

    func testSecondEventNeedsAnAnswer() async {
        let fake = Fake()
        fake.focus = [.other, .other, .unknown]
        _ = await raise(fake).run()
        XCTAssertEqual(fake.posted, 1, "после события программа замолчала — второе вслепую не шлём")
    }

    func testSlowAnswerIsAwaited() async {
        let fake = Fake()
        fake.focus = [.unknown, .unknown, .unknown, .target]
        let outcome = await raise(fake).run()
        XCTAssertEqual(outcome.focus, "main")
    }

    func testNoEventForStreamHeldButtonOrMissingFunction() async {
        let stream = Fake(), held = Fake(), missing = Fake()
        for fake in [stream, held, missing] { fake.focus = [.other] }
        held.isButtonDown = true
        missing.postAnswers = false
        _ = await raise(stream, mayPost: false).run()
        _ = await raise(held).run()
        _ = await raise(missing).run()
        XCTAssertEqual([stream.posted, held.posted, missing.posted], [0, 0, 1])
    }

    func testCancelledClickStops() async {
        // Отменяют в ожидании ответа программы о фокусе.
        let late = Fake()
        late.focus = [.other]
        var task: Task<DockRaise.Outcome, Never>?
        late.onPause = { task?.cancel() }
        let running = raise(late)
        task = Task { await running.run() }
        let outcome = await task?.value
        XCTAssertEqual(outcome?.isCancelled, true)
        XCTAssertEqual(late.posted, 0)
        // Отменяют, пока ждём выхода программы вперёд: запасная активация уже не нужна.
        let early = Fake()
        early.bringWorks = false
        early.onPause = { task?.cancel() }
        let second = raise(early)
        task = Task { await second.run() }
        let stopped = await task?.value
        XCTAssertEqual(stopped?.isCancelled, true)
        XCTAssertEqual(early.activated, 0)
    }
}
