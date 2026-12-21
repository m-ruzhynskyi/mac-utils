import XCTest
import MUL10n
@testable import MUPCRemote

/// «Питание ПК» (MU Link §6.8): строка ПК после «Перезагрузить / Выключить / Сон» и тексты подтверждения.
final class PCPowerControlTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    // MARK: машина состояний

    private func accepted(_ action: PCPowerAction, at t: TimeInterval = 1) -> PCPowerTracker {
        var tr = PCPowerTracker()
        tr.send(action, force: false, now: t0)
        tr.reply(.done, now: at(t))
        return tr
    }

    func testRestartGoesDownAndComesBack() {
        var t = PCPowerTracker()
        t.send(.restart, force: false, now: t0)
        XCTAssertEqual(t.state?.phase, .sending)
        XCTAssertTrue(t.quiet(now: at(1)), "ответ ещё в пути — ПК мог уже начать выключаться")
        XCTAssertTrue(t.state?.inFlight ?? false, "⏻ ждёт — вторая команда не заменит первую")
        t.reply(.done, now: at(1))
        XCTAssertEqual(t.state?.phase, .accepted)
        XCTAssertTrue(t.quiet(now: at(2)))
        XCTAssertNil(t.link(online: false, now: at(4)))
        XCTAssertEqual(t.state?.phase, .goingDown)
        XCTAssertEqual(t.nextDeadline, at(4 + PCPowerTracker.restartWait))
        XCTAssertTrue(t.quiet(now: at(4 + 90)), "«пропал» от Moonlight приходит через минуту тишины — молчим")
        XCTAssertEqual(t.link(online: true, now: at(72)), .back(after: 72))
        XCTAssertEqual(t.state?.phase, .back(after: 72))
        XCTAssertFalse(t.quiet(now: at(73)), "ПК вернулся — тревоги снова как обычно")
        XCTAssertTrue(t.quietReturn(now: at(73)), "только «вернулся» от Moonlight не повторяем")
        XCTAssertFalse(t.quietReturn(now: at(72 + PCPowerTracker.returnQuiet)))
        XCTAssertNil(t.tick(now: at(72 + PCPowerTracker.backShown - 1)))
        XCTAssertNotNil(t.state)
        XCTAssertNil(t.tick(now: at(72 + PCPowerTracker.backShown)))
        XCTAssertNil(t.state, "«Перезагружен за …» гаснет сам")
    }

    func testBackThenPowerCutIsNotOurs() {
        var t = accepted(.restart)
        _ = t.link(online: false, now: at(3))
        _ = t.link(online: true, now: at(70))
        XCTAssertFalse(t.quiet(now: at(300)), "свет пропал через 4 мин после возврата — тревога")
        _ = t.link(online: false, now: at(300))
        XCTAssertNil(t.state)
    }

    func testRestartNotBackThenLateReturn() {
        var t = accepted(.restart)
        _ = t.link(online: false, now: at(2))
        XCTAssertEqual(t.tick(now: at(2 + PCPowerTracker.restartWait)), .notBack)
        XCTAssertEqual(t.state?.phase, .notBack)
        XCTAssertFalse(t.quiet(now: at(2 + PCPowerTracker.restartWait)), "не вернулся за 5 мин — тревоги не глушим")
        XCTAssertEqual(t.link(online: true, now: at(420)), .back(after: 420), "вернулся позже — тоже перезагрузился")
        var gone = accepted(.restart)
        _ = gone.link(online: false, now: at(2))
        _ = gone.tick(now: at(2 + PCPowerTracker.restartWait))
        _ = gone.tick(now: at(2 + PCPowerTracker.restartWait + PCPowerTracker.notBackShown))
        XCTAssertNil(gone.state, "«не вернулся» гаснет сам")
    }

    func testShutdownOffQuietOnlyFirstMinutes() {
        var t = accepted(.shutdown)
        _ = t.link(online: false, now: at(9))
        XCTAssertEqual(t.state?.phase, .off)
        XCTAssertEqual(t.state?.changedAt, at(9))
        XCTAssertTrue(t.quiet(now: at(9 + PCPowerTracker.quietAfterDrop - 1)))
        XCTAssertFalse(t.quiet(now: at(9 + PCPowerTracker.quietAfterDrop)), "выключен — строка видна, тревоги уже нет")
        XCTAssertNotNil(t.persistent, "переживает перезапуск Mac Utils")
        XCTAssertNil(t.tick(now: at(3600)))
        XCTAssertEqual(t.state?.phase, .off)
        XCTAssertNil(t.tick(now: at(9 + PCPowerTracker.keptShown)))
        XCTAssertNil(t.state, "через 12 ч «выключен с этого Mac в 21:42» без даты уже врёт")
        var back = accepted(.shutdown)
        _ = back.link(online: false, now: at(9))
        _ = back.link(online: true, now: at(9000))
        XCTAssertNil(back.state, "разбудили — «выключен с этого Mac» больше не правда")
    }

    func testRestoredOldOffIsNotQuiet() {
        let s = PCPowerState(action: .shutdown, force: false, phase: .off, sentAt: at(-7200), changedAt: at(-7190))
        let t = PCPowerTracker(state: s)
        XCTAssertFalse(t.quiet(now: t0), "после перезапуска Mac Utils «выключен» не глушит тревог")
    }

    func testSleepAsleepAndWake() {
        var t = accepted(.sleep)
        _ = t.link(online: false, now: at(3))
        XCTAssertEqual(t.state?.phase, .asleep)
        XCTAssertNotNil(t.persistent)
        XCTAssertTrue(t.quiet(now: at(60)))
        XCTAssertFalse(t.quiet(now: at(3 + PCPowerTracker.quietAfterDrop)))
        _ = t.link(online: true, now: at(600))
        XCTAssertNil(t.state)
    }

    func testSleepStuckIsNotQuietAndFades() {
        var t = accepted(.sleep)
        XCTAssertEqual(t.tick(now: at(61)), .stuck(.sleep))
        XCTAssertFalse(t.quiet(now: at(62)), "не заснул — ПК на связи, тревоги как обычно")
        XCTAssertEqual(t.nextDeadline, at(61 + PCPowerTracker.stuckShown))
        _ = t.tick(now: at(61 + PCPowerTracker.stuckShown))
        XCTAssertNil(t.state, "«не заснул» гаснет сам")
        var late = accepted(.sleep)
        _ = late.tick(now: at(61))
        _ = late.link(online: false, now: at(61 + PCPowerTracker.stuckShown + 1))
        XCTAssertNil(late.state, "пропал позже — не наш сон: без «спит с …»")
        var soon = accepted(.sleep)
        _ = soon.tick(now: at(61))
        _ = soon.link(online: false, now: at(90))
        XCTAssertNil(soon.state, "«не заснул» и потом пропал — сон не вышел, пропажа не наша: тревоги не глушим")
        XCTAssertFalse(soon.quiet(now: at(91)))
    }

    func testStuckAfterMinuteThenForce() {
        var t = accepted(.shutdown)
        XCTAssertNil(t.tick(now: at(60)))
        XCTAssertEqual(t.tick(now: at(61)), .stuck(.shutdown))
        XCTAssertEqual(t.state?.phase, .stuck)
        XCTAssertFalse(t.quiet(now: at(62)))
        XCTAssertFalse(t.state?.inFlight ?? true, "«не выключился» — можно снова")
        t.send(.shutdown, force: true, now: at(70))
        XCTAssertEqual(t.state?.force, true)
        t.reply(.done, now: at(71))
        _ = t.link(online: false, now: at(75))
        XCTAssertEqual(t.state?.phase, .off)
    }

    func testStuckThenLinkDropsSoonIsOffAndKeepDismisses() {
        var t = accepted(.shutdown)
        _ = t.tick(now: at(61))
        _ = t.link(online: false, now: at(90))
        XCTAssertEqual(t.state?.phase, .off, "человек на ПК нажал «Всё равно выключить»")
        XCTAssertTrue(t.quiet(now: at(100)))
        var k = accepted(.restart)
        _ = k.tick(now: at(61))
        k.dismiss()
        XCTAssertNil(k.state, "«Оставить»")
        XCTAssertFalse(k.quiet(now: at(62)))
    }

    func testNoAnswerIsUnsureThenDropMeansDone() {
        for reply in [PCPowerReply.noAnswer, .notConnected, .windows(code: nil)] {
            var t = PCPowerTracker()
            t.send(.shutdown, force: false, now: t0)
            t.reply(reply, now: at(6))
            XCTAssertEqual(t.state?.phase, .unsure(reply), "\(reply): не «ничего не произошло»")
            XCTAssertTrue(t.quiet(now: at(30)), "\(reply): ПК, может, выключается — коротко молчим")
            XCTAssertTrue(t.state?.inFlight ?? false)
            _ = t.link(online: false, now: at(20))
            XCTAssertEqual(t.state?.phase, .off, "\(reply): пропал — команда сработала")
        }
    }

    func testNoAnswerAndStillOnlineIsNotDoneAfterTwoMinutes() {
        var t = PCPowerTracker()
        t.send(.restart, force: false, now: t0)
        t.reply(.noAnswer, now: at(6))
        XCTAssertFalse(t.quiet(now: at(6 + PCPowerTracker.unsureWait)), "молчим не дольше 2 мин")
        _ = t.tick(now: at(6 + PCPowerTracker.unsureWait))
        XCTAssertEqual(t.state?.phase, .failed(.noAnswer))
        XCTAssertFalse(t.quiet(now: at(130)))
    }

    func testLinkDropBeforeReplyCountsAsDone() {
        var t = PCPowerTracker()
        t.send(.restart, force: false, now: t0)
        _ = t.link(online: false, now: at(2))
        XCTAssertEqual(t.state?.phase, .sending)
        t.reply(.notConnected, now: at(2))
        XCTAssertEqual(t.state?.phase, .goingDown, "обрыв раньше ответа — ПК уже перезагружается")
        XCTAssertEqual(t.state?.changedAt, at(2))
        var done = PCPowerTracker()
        done.send(.sleep, force: false, now: t0)
        _ = done.link(online: false, now: at(1))
        done.reply(.done, now: at(1))
        XCTAssertEqual(done.state?.phase, .asleep)
    }

    func testFailuresShowThenFadeAndNeverQuiet() {
        for reply in [PCPowerReply.disabled, .busy, .unsupported, .windows(code: 5), .other("x")] {
            var t = PCPowerTracker()
            t.send(.restart, force: false, now: t0)
            t.reply(reply, now: at(1))
            XCTAssertEqual(t.state?.phase, .failed(reply))
            XCTAssertFalse(t.quiet(now: at(1)), "\(reply): ПК не выключается — тревоги не глушим")
            XCTAssertNil(t.persistent)
            _ = t.link(online: false, now: at(2))
            XCTAssertEqual(t.state?.phase, .failed(reply), "обрыв после отказа — не наша команда")
            _ = t.tick(now: at(1 + PCPowerTracker.failedShown))
            XCTAssertNil(t.state)
        }
        var r = PCPowerTracker()
        r.reject(.shutdown, force: false, reply: .notConnected, now: t0)
        XCTAssertEqual(r.state?.phase, .failed(.notConnected), "не на связи — команда не ушла")
        XCTAssertFalse(r.quiet(now: t0))
    }

    func testSendingQuietIsBounded() {
        var t = PCPowerTracker()
        t.send(.shutdown, force: false, now: t0)
        XCTAssertFalse(t.quiet(now: at(PCPowerTracker.sendingQuiet)))
        _ = t.tick(now: at(PCPowerTracker.sendingQuiet))
        XCTAssertEqual(t.state?.phase, .unsure(.noAnswer))
    }

    func testLateReplyAfterNewStateIsIgnored() {
        var t = PCPowerTracker()
        t.send(.restart, force: false, now: t0)
        t.reply(.disabled, now: at(1))
        t.reply(.done, now: at(2))
        XCTAssertEqual(t.state?.phase, .failed(.disabled), "ответ — только на ждущую команду")
    }

    func testAckErrorsMapToReplies() {
        XCTAssertEqual(PCPowerReply.from(error: "disabled"), .disabled)
        XCTAssertEqual(PCPowerReply.from(error: "busy"), .busy)
        XCTAssertEqual(PCPowerReply.from(error: "unsupported"), .unsupported)
        XCTAssertEqual(PCPowerReply.from(error: "win-5"), .windows(code: 5))
        XCTAssertEqual(PCPowerReply.from(error: "win-timeout"), .windows(code: nil))
        XCTAssertTrue(PCPowerTracker.isUnsure(.from(error: "win-timeout")), "shutdown.exe не вышел вовремя — мог сработать")
        XCTAssertTrue(PCPowerTracker.isUnsure(.from(error: "win-exit")))
        XCTAssertFalse(PCPowerTracker.isUnsure(.from(error: "win-5")))
        XCTAssertEqual(PCPowerReply.from(error: "access-denied"), .other("access-denied"))
    }

    func testPersistentStateRoundTrips() throws {
        var t = PCPowerTracker()
        t.send(.shutdown, force: true, now: t0)
        t.reply(.done, now: at(1))
        _ = t.link(online: false, now: at(5))
        let data = try JSONEncoder().encode(try XCTUnwrap(t.persistent))
        XCTAssertEqual(try JSONDecoder().decode(PCPowerState.self, from: data), t.state)
        // Сохранённое до droppedAt — читается.
        let old = #"{"action":"shutdown","force":false,"phase":{"off":{}},"sentAt":0,"changedAt":1}"#
        XCTAssertEqual(try JSONDecoder().decode(PCPowerState.self, from: Data(old.utf8)).phase, .off)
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
        XCTAssertEqual(PCPowerText.consequences(.shutdown, force: false, pc: pc(session: console), wakeShown: false).last?.text,
                       "Включить снова: сначала включите «Показывать «Разбудить»» в Параметрах", "кнопка скрыта — не обещаем её")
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
        XCTAssertEqual(PCPowerText.line(state(.shutdown, .unsure(.noAnswer)), appName: nil, calendar: cal),
                       "ПК не ответил — ждём до 2 мин, пропадёт ли он со связи")
        XCTAssertEqual(PCPowerText.line(state(.shutdown, .failed(.noAnswer)), appName: nil, calendar: cal),
                       "ПК не ответил и остался на связи — команда, похоже, не выполнена")
        XCTAssertEqual(PCPowerText.line(state(.shutdown, .failed(.disabled)), appName: "MU Station", calendar: cal),
                       "Не выполнено: на ПК выключено «Питание с Mac» (MU Station → Функции)")
        XCTAssertEqual(PCPowerText.line(state(.restart, .failed(.windows(code: 5))), appName: nil, calendar: cal), "Windows не дала: нет прав (код 5)")
        XCTAssertEqual(PCPowerText.line(state(.sleep, .failed(.windows(code: 2))), appName: nil, calendar: cal), "Сон на этом ПК недоступен (код 2)")
        XCTAssertEqual(PCPowerText.line(state(.restart, .failed(.windows(code: 2))), appName: nil, calendar: cal), "Windows не выполнила команду (код 2)")
        XCTAssertEqual(PCPowerText.line(state(.restart, .failed(.windows(code: 1115))), appName: nil, calendar: cal),
                       "Windows уже выключается — закончите на самом ПК")
        XCTAssertEqual(PCPowerText.pill(state(.shutdown, .stuck)), "не выключился")
        XCTAssertTrue(PCPowerText.warns(state(.shutdown, .stuck)))
        XCTAssertFalse(PCPowerText.warns(state(.shutdown, .off)))
        XCTAssertNil(PCPowerText.pill(state(.restart, .back(after: 5))))
        // «Не заснул» — только «Оставить»; «прошлая команда ещё выполняется» — ещё и «принудительно».
        XCTAssertTrue(PCPowerText.offersKeep(state(.sleep, .stuck)))
        XCTAssertFalse(PCPowerText.offersForce(state(.sleep, .stuck)))
        XCTAssertTrue(PCPowerText.offersForce(state(.shutdown, .stuck)))
        XCTAssertTrue(PCPowerText.offersForce(state(.restart, .failed(.busy))))
        XCTAssertFalse(PCPowerText.offersKeep(state(.restart, .failed(.disabled))))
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
