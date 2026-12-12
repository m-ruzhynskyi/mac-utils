@testable import MUWindowsAppQuiet
import XCTest

/// «Подключаться без окна Windows App»: решения по снимкам окон, без системы.
final class WindowsAppQuietMachineTests: XCTestCase {
    private let cc = WindowsAppWindow(index: 0, kind: .connectionCenter)
    private func session(_ index: Int = 1) -> WindowsAppWindow { WindowsAppWindow(index: index, kind: .session) }

    /// Запустили сами: Connection Center закрывается, окно сеанса показывается; после сеанса — выход.
    func testLaunchedByUsHidesConnectionCenterAndQuitsAfterSession() {
        var m = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        XCTAssertEqual(m.step([], running: true, now: 0.3), [], "окон ещё нет — ждём")
        XCTAssertEqual(m.step([cc], running: true, now: 0.6), [], "только Connection Center (скрыт) — ждём сеанс")
        XCTAssertEqual(m.step([cc, session()], running: true, now: 1), [.close(index: 0), .reveal(session: 1)])
        XCTAssertEqual(m.phase, .session)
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
        // Пароль введён, лист ушёл — Connection Center закрывать уже поздно: сеанс показан, решение принято.
        XCTAssertEqual(m.phase, .session)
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
        XCTAssertEqual(m.phase, .session)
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
    func testSecondConnectKeepsLaunchedByUs() {
        var m = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        _ = m.step([cc, session()], running: true, now: 1)
        var second = m.next(keepsConnectionCenter: false, now: 10)
        XCTAssertTrue(second.launchedByUs)
        XCTAssertEqual(second.step([cc, session(), session(2)], running: true, now: 11), [.close(index: 0), .reveal(session: 1)])
        // Прошлое уже закончилось — второй раз Windows App «наш» уже не считается.
        var done = WindowsAppQuietMachine(launchedByUs: true, keepsConnectionCenter: false, now: 0)
        _ = done.step([], running: true, now: 20)
        XCTAssertTrue(done.isDone)
        XCTAssertFalse(done.next(keepsConnectionCenter: false, now: 30).launchedByUs)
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
