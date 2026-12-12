@testable import MUWindowsAppQuiet
import XCTest

/// «Подключаться без окна Windows App»: решения по снимкам окон, без системы.
final class WindowsAppQuietMachineTests: XCTestCase {
    private let cc = WindowsAppWindow(index: 0, kind: .connectionCenter)
    private func session(_ index: Int = 1, _ title: String = "Мини-ПК") -> WindowsAppWindow {
        WindowsAppWindow(index: index, kind: .session, title: title)
    }

    /// Запустили сами: Connection Center закрывается, окно сеанса показывается; после сеанса — выход.
    func testLaunchedByUsHidesConnectionCenterAndQuitsAfterSession() {
        var m = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        XCTAssertEqual(m.step([], running: true, now: 0.3), [], "окон ещё нет — ждём")
        XCTAssertEqual(m.step([cc], running: true, now: 0.6), [], "только Connection Center (скрыт) — ждём сеанс")
        XCTAssertEqual(m.step([cc, session()], running: true, now: 1), [.close(index: 0), .reveal(session: 1)])
        XCTAssertEqual(m.phase, .session(since: 1))
        XCTAssertEqual(m.step([session()], running: true, now: 5), [])
        XCTAssertEqual(m.step([], running: true, now: 60), [], "сеанс закрыт — ждём quitGrace")
        XCTAssertEqual(m.step([cc], running: true, now: 61), [], "Windows App сам показал Connection Center — ещё ждём")
        XCTAssertEqual(m.step([cc], running: true, now: 62.1), [.quit, .finish])
        XCTAssertTrue(m.isDone)
    }

    /// Windows App уже работал и Connection Center был на экране: ничего не закрываем и не выходим.
    func testRunningWithVisibleConnectionCenterKeepsItAndDoesNotQuit() {
        var m = WindowsAppQuietMachine(launchedByUs: false, keepsConnectionCenter: true, now: 0)
        XCTAssertEqual(m.step([cc, session()], running: true, now: 1), [.reveal(session: 1)])
        XCTAssertEqual(m.step([cc], running: true, now: 10), [])
        XCTAssertEqual(m.step([cc], running: true, now: 13), [.finish])
    }

    /// Работал, но Connection Center на экране не было: закрываем появившийся из-за нашего нажатия, выход — нет.
    func testRunningWithoutConnectionCenterClosesItButDoesNotQuit() {
        var m = WindowsAppQuietMachine(launchedByUs: false, keepsConnectionCenter: false, now: 0)
        XCTAssertEqual(m.step([cc, session()], running: true, now: 1), [.close(index: 0), .reveal(session: 1)])
        _ = m.step([], running: true, now: 10)
        XCTAssertEqual(m.step([], running: true, now: 13), [.finish])
    }

    /// Лист пароля или сертификата на Connection Center: показать сразу, это окно не закрывать никогда.
    func testSheetRevealsAtOnceAndIsNeverClosed() {
        var m = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        let asking = WindowsAppWindow(index: 0, kind: .connectionCenter, hasSheet: true)
        XCTAssertEqual(m.step([asking], running: true, now: 0.5), [.reveal(session: nil)])
        XCTAssertEqual(m.step([asking], running: true, now: 1), [], "показали один раз")
        XCTAssertEqual(m.step([asking, session()], running: true, now: 4), [.reveal(session: 1)], "с листом не закрываем")
        XCTAssertEqual(m.phase, .session(since: 4))
    }

    /// Диалог (окно не сеанса и не Connection Center) — показать сразу, без закрытий.
    func testDialogRevealsAtOnce() {
        var m = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        let dialog = WindowsAppWindow(index: 1, kind: .other, isStandard: false)
        XCTAssertEqual(m.step([cc, dialog], running: true, now: 0.5), [.reveal(session: nil)])
    }

    /// Окна сеанса нет 15 с (ПК не отвечает): показать всё, как есть, и больше не вмешиваться — не выходить.
    func testTimeoutRevealsEverythingAndStops() {
        var m = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        XCTAssertEqual(m.step([cc], running: true, now: 14.9), [])
        XCTAssertEqual(m.step([cc], running: true, now: 15), [.reveal(session: nil), .finish])
        XCTAssertTrue(m.isDone)
        XCTAssertEqual(m.step([cc], running: true, now: 40), [])
    }

    /// Сеанс переоткрылся за quitGrace (переподключение) — не выходим.
    func testReconnectWithinGraceKeepsWindowsApp() {
        var m = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        _ = m.step([cc, session()], running: true, now: 1)
        XCTAssertEqual(m.step([], running: true, now: 20), [])
        XCTAssertEqual(m.step([session(2)], running: true, now: 21), [])
        if case .session = m.phase {} else { XCTFail("снова сеанс: \(m.phase)") }
    }

    /// Человек сам открыл Connection Center во время сеанса — после сеанса не выходим.
    func testUserOpenedConnectionCenterDuringSessionPreventsQuit() {
        var m = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        _ = m.step([cc, session()], running: true, now: 1)
        _ = m.step([cc, session()], running: true, now: 5)
        _ = m.step([cc], running: true, now: 30)
        XCTAssertEqual(m.step([cc], running: true, now: 33), [.finish])
    }

    /// После сеанса открыто ещё что-то (настройки Windows App, диалог) — не выходим.
    func testOtherWindowAfterSessionPreventsQuit() {
        var m = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        _ = m.step([cc, session()], running: true, now: 1)
        let settings = WindowsAppWindow(index: 3, kind: .other)
        _ = m.step([settings], running: true, now: 30)
        XCTAssertEqual(m.step([settings], running: true, now: 33), [.finish])
    }

    /// Windows App вышел сам — перестаём следить.
    func testAppQuitFinishes() {
        var m = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        XCTAssertEqual(m.step([], running: false, now: 1), [.finish])
        XCTAssertTrue(m.isDone)
    }

    /// Второе «Подключиться» во время сеанса: Windows App уже работает, но его запускали мы — после всех сеансов выход.
    /// Старое окно сеанса не в счёт: ждём новое, Connection Center, появившийся чуть позже, — закрываем (ревью П1).
    func testSecondConnectWaitsForNewSessionWindow() {
        var m = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        _ = m.step([cc, session(1, "Мини-ПК")], running: true, now: 1)
        var second = m.next(keepsConnectionCenter: false, existingSessions: ["Мини-ПК"], expectedTitles: ["Рабочий ПК"], now: 10)
        XCTAssertTrue(second.launchedByUs)
        XCTAssertEqual(second.step([session(1, "Мини-ПК")], running: true, now: 10.3), [], "старый сеанс — ждём новый")
        XCTAssertEqual(second.step([session(1, "Мини-ПК"), cc], running: true, now: 10.6), [])
        XCTAssertEqual(second.step([session(1, "Мини-ПК"), cc, session(2, "Рабочий ПК")], running: true, now: 11),
                       [.close(index: 0), .reveal(session: 2)])
        // Connection Center вернулся в первые секунды — ещё наш запуск: закрыть, а не считать открытым человеком.
        XCTAssertEqual(second.step([cc, session(1, "Мини-ПК"), session(2, "Рабочий ПК")], running: true, now: 12), [.close(index: 0)])
        XCTAssertFalse(second.connectionCenterUsed)
        // Прошлое уже закончилось — второй раз Windows App «наш» уже не считается.
        var done = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        _ = done.step([], running: true, now: 20)
        XCTAssertTrue(done.isDone)
        XCTAssertFalse(done.next(keepsConnectionCenter: false, now: 30).launchedByUs)
    }

    /// То же подключение ещё открыто — Windows App просто поднимает его окно: берём старое окно через reuseDelay.
    func testSameConnectionReusesItsWindow() {
        var m = WindowsAppQuietMachine(launchedByUs: false, keepsConnectionCenter: false, existingSessions: ["Мини-ПК", "Рабочий ПК"],
                                       expectedTitles: ["Рабочий ПК", "100.64.0.9"], now: 0)
        let windows = [session(0, "Мини-ПК"), session(1, "Рабочий ПК")]
        XCTAssertEqual(m.step(windows, running: true, now: 0.5), [])
        XCTAssertEqual(m.step(windows, running: true, now: 1), [.reveal(session: 1)])
    }

    /// Среди новых окон — сначала похожее на подключение (по адресу из `.rdp`).
    func testPrefersExpectedTitleAmongNewWindows() {
        var m = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, expectedTitles: ["mini", "100.64.0.9"], now: 0)
        XCTAssertEqual(m.step([session(0, "Другое"), session(1, "100.64.0.9")], running: true, now: 1), [.reveal(session: 1)])
    }

    /// Лист пароля или сертификата: пока он на экране, таймаут стоит (ревью П3); но не дольше askLimit.
    func testAskingPausesTimeout() {
        var m = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        let asking = WindowsAppWindow(index: 0, kind: .connectionCenter, hasSheet: true)
        XCTAssertEqual(m.step([asking], running: true, now: 1), [.reveal(session: nil)])
        XCTAssertEqual(m.step([asking], running: true, now: 40), [], "человек вводит пароль — ждём")
        XCTAssertEqual(m.step([cc], running: true, now: 50), [], "лист ушёл в 40 — 15 с от него")
        XCTAssertEqual(m.step([cc, session()], running: true, now: 54), [.close(index: 0), .reveal(session: 1)])
        var long = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        _ = long.step([asking], running: true, now: 1)
        XCTAssertEqual(long.step([asking], running: true, now: 120), [.finish], "показан раньше — только перестать следить")
    }

    /// Диалог с заголовком — не сеанс (ревью П6): показать, не закрывать Connection Center.
    func testTitledDialogIsNotSession() {
        var m = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        let dialog = WindowsAppWindow(index: 1, kind: .session, title: "Не удалось подключиться", isStandard: false)
        XCTAssertEqual(m.step([cc, dialog], running: true, now: 0.5), [.reveal(session: nil)])
        if case .waiting = m.phase {} else { XCTFail("ещё ждём сеанс: \(m.phase)") }
    }

    func testClassifier() {
        let c = WindowsAppWindowClassifier(ownTitles: ["Windows App", "Settings", "Настройки"])
        XCTAssertEqual(c.kind(title: "Windows App", appName: "Windows App"), .connectionCenter)
        XCTAssertEqual(c.kind(title: "Microsoft Remote Desktop", appName: "Windows App"), .connectionCenter)
        XCTAssertEqual(c.kind(title: "Settings", appName: "Windows App"), .other)
        XCTAssertEqual(c.kind(title: "Мини-ПК", appName: "Windows App"), .session)
        XCTAssertEqual(c.kind(title: nil, appName: "Windows App"), .other)
        XCTAssertEqual(c.kind(title: "  ", appName: "Windows App"), .other)
    }
}
