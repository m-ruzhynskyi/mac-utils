import XCTest
import MUL10n
@testable import MUPCRemote

/// «Питание ПК» (MU Link §6.8): строка ПК после «Перезагрузить / Выключить / Сон» и тексты подтверждения.
final class PCPowerControlTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    // MARK: машина состояний

    func testRestartGoesDownAndComesBack() {
        var t = PCPowerTracker()
        t.send(.restart, force: false, now: t0)
        XCTAssertEqual(t.state?.phase, .sending)
        XCTAssertFalse(t.expectsOffline, "до ответа ПК — ещё не наша пропажа")
        t.reply(.done, now: at(1))
        XCTAssertEqual(t.state?.phase, .accepted)
        XCTAssertTrue(t.expectsOffline)
        XCTAssertNil(t.link(online: false, now: at(4)))
        XCTAssertEqual(t.state?.phase, .goingDown)
        XCTAssertEqual(t.nextDeadline, at(4 + PCPowerTracker.restartWait))
        XCTAssertEqual(t.link(online: true, now: at(72)), .back(after: 72))
        XCTAssertEqual(t.state?.phase, .back(after: 72))
        XCTAssertNil(t.tick(now: at(72 + PCPowerTracker.backShown - 1)))
        XCTAssertNotNil(t.state)
        XCTAssertNil(t.tick(now: at(72 + PCPowerTracker.backShown)))
        XCTAssertNil(t.state, "«Перезагружен за …» гаснет сам")
    }

    func testRestartNotBackThenLateReturn() {
        var t = PCPowerTracker()
        t.send(.restart, force: false, now: t0)
        t.reply(.done, now: at(1))
        _ = t.link(online: false, now: at(2))
        XCTAssertEqual(t.tick(now: at(2 + PCPowerTracker.restartWait)), .notBack)
        XCTAssertEqual(t.state?.phase, .notBack)
        XCTAssertTrue(t.expectsOffline, "не вернулся — всё равно наша перезагрузка, без «похоже, нет света»")
        XCTAssertEqual(t.link(online: true, now: at(420)), .back(after: 420), "вернулся позже — тоже перезагрузился")
    }

    func testShutdownIsOffUntilPCReturns() {
        var t = PCPowerTracker()
        t.send(.shutdown, force: false, now: t0)
        t.reply(.done, now: at(1))
        _ = t.link(online: false, now: at(9))
        XCTAssertEqual(t.state?.phase, .off)
        XCTAssertEqual(t.state?.changedAt, at(9))
        XCTAssertNil(t.nextDeadline, "выключен — пока ПК не вернётся")
        XCTAssertNotNil(t.persistent, "переживает перезапуск Mac Utils")
        XCTAssertNil(t.tick(now: at(86_400)))
        XCTAssertEqual(t.state?.phase, .off)
        _ = t.link(online: true, now: at(90_000))
        XCTAssertNil(t.state, "разбудили — «выключен с этого Mac» больше не правда")
    }

    func testSleepAsleepAndWake() {
        var t = PCPowerTracker()
        t.send(.sleep, force: false, now: t0)
        t.reply(.done, now: at(1))
        _ = t.link(online: false, now: at(3))
        XCTAssertEqual(t.state?.phase, .asleep)
        XCTAssertNotNil(t.persistent)
        _ = t.link(online: true, now: at(600))
        XCTAssertNil(t.state)
    }

    func testStuckAfterMinuteThenForce() {
        var t = PCPowerTracker()
        t.send(.shutdown, force: false, now: t0)
        t.reply(.done, now: at(1))
        XCTAssertNil(t.tick(now: at(60)))
        XCTAssertEqual(t.tick(now: at(61)), .stuck(.shutdown))
        XCTAssertEqual(t.state?.phase, .stuck)
        // «Выключить принудительно» — новая команда с force.
        t.send(.shutdown, force: true, now: at(70))
        XCTAssertEqual(t.state?.force, true)
        t.reply(.done, now: at(71))
        _ = t.link(online: false, now: at(75))
        XCTAssertEqual(t.state?.phase, .off)
    }

    func testStuckThenLinkDropsIsOffAndKeepDismisses() {
        var t = PCPowerTracker()
        t.send(.shutdown, force: false, now: t0)
        t.reply(.done, now: at(1))
        _ = t.tick(now: at(61))
        _ = t.link(online: false, now: at(90))
        XCTAssertEqual(t.state?.phase, .off, "человек на ПК нажал «Всё равно выключить»")
        var k = PCPowerTracker()
        k.send(.restart, force: false, now: t0)
        k.reply(.done, now: at(1))
        _ = k.tick(now: at(61))
        k.dismiss()
        XCTAssertNil(k.state, "«Оставить»")
        XCTAssertFalse(k.expectsOffline)
    }

    func testFailuresShowThenFade() {
        for reply in [PCPowerReply.disabled, .busy, .unsupported, .noAnswer, .notConnected, .windows(code: 5), .other("x")] {
            var t = PCPowerTracker()
            t.send(.restart, force: false, now: t0)
            t.reply(reply, now: at(1))
            XCTAssertEqual(t.state?.phase, .failed(reply))
            XCTAssertFalse(t.expectsOffline, "\(reply): ПК не выключается — тревоги не глушим")
            XCTAssertNil(t.persistent)
            _ = t.link(online: false, now: at(2))
            XCTAssertEqual(t.state?.phase, .failed(reply), "обрыв после отказа — не наша команда")
            _ = t.tick(now: at(1 + PCPowerTracker.failedShown))
            XCTAssertNil(t.state)
        }
    }

    func testLateReplyAfterNewStateIsIgnored() {
        var t = PCPowerTracker()
        t.send(.restart, force: false, now: t0)
        t.reply(.noAnswer, now: at(12))
        t.reply(.done, now: at(13))
        XCTAssertEqual(t.state?.phase, .failed(.noAnswer), "ответ — только на ждущую команду")
    }

    func testAckErrorsMapToReplies() {
        XCTAssertEqual(PCPowerReply.from(error: "disabled"), .disabled)
        XCTAssertEqual(PCPowerReply.from(error: "busy"), .busy)
        XCTAssertEqual(PCPowerReply.from(error: "unsupported"), .unsupported)
        XCTAssertEqual(PCPowerReply.from(error: "win-5"), .windows(code: 5))
        XCTAssertEqual(PCPowerReply.from(error: "win-timeout"), .windows(code: nil))
        XCTAssertEqual(PCPowerReply.from(error: "access-denied"), .other("access-denied"))
    }

    func testPersistentStateRoundTrips() throws {
        var t = PCPowerTracker()
        t.send(.shutdown, force: true, now: t0)
        t.reply(.done, now: at(1))
        _ = t.link(online: false, now: at(5))
        let data = try JSONEncoder().encode(try XCTUnwrap(t.persistent))
        XCTAssertEqual(try JSONDecoder().decode(PCPowerState.self, from: data), t.state)
    }

    // MARK: тексты

    private func pc(session: PCRemoteInfo.Session? = nil, wake: PCRemoteInfo.Wake? = .ready) -> PCRemoteInfo {
        var p = PCRemoteInfo(id: "main", name: "Мини-ПК", link: .online, session: session, wake: wake)
        p.powerSupport = .supported
        return p
    }

    private func texts(_ lines: [PCPowerText.Line]) -> [String] { lines.map(\.text) }

    override func setUp() { super.setUp(); MUL10n.language = .ru }
    override func tearDown() { MUL10n.language = .ru; super.tearDown() }

    func testConsequencesOnlyWhatIsTrue() {
        let rdp = PCRemoteInfo.Session(kind: .rdp, state: .active, fromThisMac: true)
        XCTAssertEqual(texts(PCPowerText.consequences(.restart, force: false, pc: pc(session: rdp))),
                       ["RDP-сеанс с этого Mac оборвётся", "Программы с несохранёнными изменениями попросят сохранить — на самом ПК"])
        let other = PCRemoteInfo.Session(kind: .rdp, state: .active, fromThisMac: false, client: "OFFICE")
        XCTAssertEqual(texts(PCPowerText.consequences(.restart, force: false, pc: pc(session: other))),
                       ["Программы с несохранёнными изменениями попросят сохранить — на самом ПК"], "чужой RDP — не «с этого Mac»")
        let console = PCRemoteInfo.Session(kind: .console, state: .active, idleSec: 130)
        let off = PCPowerText.consequences(.shutdown, force: false, pc: pc(session: console))
        XCTAssertEqual(texts(off), ["На ПК кто-то работает: ввод 2 мин назад",
                                    "Программы с несохранёнными изменениями попросят сохранить — на самом ПК",
                                    "Включить снова: «Разбудить» из этой сети"])
        let idle = PCRemoteInfo.Session(kind: .console, state: .active, idleSec: 3600)
        XCTAssertFalse(texts(PCPowerText.consequences(.shutdown, force: false, pc: pc(session: idle))).contains { $0.hasPrefix("На ПК кто-то") },
                       "час без ввода — никто не работает")
    }

    func testShutdownSaysWhetherWakeWorks() {
        XCTAssertEqual(PCPowerText.consequences(.shutdown, force: false, pc: pc(wake: .otherNetwork)).last,
                       PCPowerText.Line(symbol: "exclamationmark.triangle", text: "Включить отсюда не выйдет — Mac не в сети ПК", warns: true))
        XCTAssertEqual(PCPowerText.consequences(.shutdown, force: false, pc: pc(wake: .noAddress)).last?.text,
                       "Включить отсюда не выйдет — ПК не сообщил MAC-адрес")
        XCTAssertFalse(texts(PCPowerText.consequences(.restart, force: false, pc: pc(wake: .otherNetwork))).contains { $0.hasPrefix("Включить") },
                       "перезагрузка включится сама")
    }

    func testForceWarnsAboutLosingWork() {
        let lines = PCPowerText.consequences(.shutdown, force: true, pc: pc())
        XCTAssertTrue(lines.contains(PCPowerText.Line(symbol: "doc", text: "Программы закроются без сохранения — несохранённое пропадёт", warns: true)))
        XCTAssertEqual(PCPowerText.confirmTitle(.shutdown, force: true, name: "Мини-ПК"), "Выключить принудительно?")
        XCTAssertEqual(PCPowerText.confirmTitle(.restart, force: false, name: "Мини-ПК"), "Перезагрузить «Мини-ПК»?")
        XCTAssertFalse(PCPowerText.needsConfirmation(.sleep))
        XCTAssertTrue(PCPowerText.needsConfirmation(.shutdown))
    }

    func testStateLines() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        func state(_ action: PCPowerAction, _ phase: PCPowerState.Phase) -> PCPowerState {
            PCPowerState(action: action, force: false, phase: phase, sentAt: t0, changedAt: at(120))
        }
        // t0 = 2027-01-15 08:00:00 UTC
        XCTAssertEqual(PCPowerText.line(state(.restart, .accepted), appName: nil, calendar: cal), "Перезагружается… · команда в 08:00")
        XCTAssertEqual(PCPowerText.line(state(.shutdown, .off), appName: nil, calendar: cal), "Выключен с этого Mac в 08:02")
        XCTAssertEqual(PCPowerText.line(state(.sleep, .asleep), appName: nil, calendar: cal), "Спит с 08:02")
        XCTAssertEqual(PCPowerText.line(state(.restart, .back(after: 72)), appName: nil, calendar: cal), "Перезагружен за 1 мин 12 с")
        XCTAssertEqual(PCPowerText.line(state(.shutdown, .failed(.disabled)), appName: "MU Station", calendar: cal),
                       "Не выполнено: на ПК выключено «Питание с Mac» (MU Station → Функции)")
        XCTAssertEqual(PCPowerText.line(state(.restart, .failed(.windows(code: 5))), appName: nil, calendar: cal), "Windows не дала: нет прав (код 5)")
        XCTAssertEqual(PCPowerText.line(state(.restart, .failed(.windows(code: 1115))), appName: nil, calendar: cal),
                       "Windows уже выключается — закончите на самом ПК")
        XCTAssertEqual(PCPowerText.pill(state(.shutdown, .stuck)), "не выключился")
        XCTAssertTrue(PCPowerText.warns(state(.shutdown, .stuck)))
        XCTAssertFalse(PCPowerText.warns(state(.shutdown, .off)))
        XCTAssertNil(PCPowerText.pill(state(.restart, .back(after: 5))))
    }

    func testDurationAndOldStation() {
        XCTAssertEqual(PCPowerText.duration(48), "48 с")
        XCTAssertEqual(PCPowerText.duration(72), "1 мин 12 с")
        XCTAssertEqual(PCPowerText.duration(120), "2 мин")
        XCTAssertEqual(PCPowerText.duration(612), "10 мин")
        XCTAssertEqual(PCPowerText.needsUpdate("MU Station"), "Обновите MU Station на ПК — эта версия не умеет выключать ПК с Mac")
    }

    func testTranslationsExist() {
        MUL10n.language = .uk
        XCTAssertEqual(PCPowerText.menuTitle(.shutdown), "Вимкнути…")
        XCTAssertEqual(PCPowerText.needsUpdate("MU Station"), "Оновіть MU Station на ПК — ця версія не вміє вимикати ПК з Mac")
        MUL10n.language = .en
        XCTAssertEqual(PCPowerText.confirmTitle(.restart, force: false, name: "Mini PC"), "Restart “Mini PC”?")
        XCTAssertEqual(PCPowerText.duration(72), "1 min 12 s")
    }
}
