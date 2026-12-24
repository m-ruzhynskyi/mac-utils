@testable import MURemoteConnections
import XCTest

/// Узнать вход в Windows и запрос прав по строкам на экране. Строки и места выдуманы.
final class PasswordPromptTests: XCTestCase {
    private func line(_ text: String, _ x: CGFloat, _ y: CGFloat, w: CGFloat = 0.03, h: CGFloat = 0.015) -> ScreenLine {
        ScreenLine(text, CGRect(x: x, y: y, width: w, height: h))
    }

    private func signIn(_ extra: [ScreenLine] = [], name: String = "Admin", field: String = "Пароль") -> [ScreenLine] {
        [line(name, 0.47, 0.5, w: 0.06, h: 0.035), line(field, 0.43, 0.572)] + extra
    }

    private let options = ScreenLine("Параметры входа", CGRect(x: 0.46, y: 0.63, width: 0.08, height: 0.015))

    func testSignInScreen() {
        let want = PasswordPrompt(kind: .signIn, user: .shown("Admin"))
        XCTAssertEqual(PasswordPromptDetector.find(in: signIn([options])), want)
        XCTAssertEqual(PasswordPromptDetector.find(in: signIn([line("ENG", 0.9, 0.95)])), want, "без параметров входа — по языку ввода")
        XCTAssertEqual(PasswordPromptDetector.find(in: signIn([line("УКР", 0.9, 0.95)])), want)
        XCTAssertEqual(PasswordPromptDetector.find(in: signIn([line("Kassa", 0.05, 0.9), line("ENG", 0.9, 0.95)])), want)
        XCTAssertEqual(PasswordPromptDetector.find(in: signIn([options, line("123 456 789 - AnyDesk", 0.4, 0.01), line("Вход", 0.1, 0.04)]), top: 0.08), want,
                       "заголовок самой программы не считается")
    }

    func testOtherPasswordFieldsAreNotSignIn() {
        XCTAssertNil(PasswordPromptDetector.find(in: signIn()), "сайт, у которого распознавание потеряло кнопку")
        XCTAssertNil(PasswordPromptDetector.find(in: signIn([line("ENG", 0.1, 0.05)])), "язык не в углу")
        XCTAssertNil(PasswordPromptDetector.find(in: signIn([line("ENG", 0.9, 0.95), line("Новости компании", 0.1, 0.2)])), "лишний текст")
        for word in ["Войти", "Sign in", "Увійти", "Отмена", "Remember me", "E-mail"] {
            XCTAssertNil(PasswordPromptDetector.find(in: signIn([options, line(word, 0.47, 0.65)])), word)
        }
        XCTAssertNil(PasswordPromptDetector.find(in: signIn(field: "ПИН-код")))
        XCTAssertNil(PasswordPromptDetector.find(in: signIn(field: "PIN")))
        XCTAssertNil(PasswordPromptDetector.find(in: signIn([line("10:24", 0.95, 0.97)])), "часы — это рабочий стол")
        XCTAssertNil(PasswordPromptDetector.find(in: signIn([line("Новости компании", 0.1, 0.2)])), "лишний текст без надписей Windows")
        XCTAssertNil(PasswordPromptDetector.find(in: [line("Пароль", 0.43, 0.57), options]), "нет имени")
        XCTAssertNil(PasswordPromptDetector.find(in: signIn([options, line("Пароль", 0.1, 0.7)])), "два поля")
        XCTAssertNil(PasswordPromptDetector.find(in: []))
    }

    func testEmptyUserName() {
        XCTAssertEqual(PasswordPromptDetector.find(in: [line("Другой пользователь", 0.45, 0.45, w: 0.1), line("Имя пользователя", 0.43, 0.53),
                                                        line("Пароль", 0.43, 0.572)])?.user, .empty)
    }

    func testElevation() {
        let lines = [line("User Account Control", 0.4, 0.2), line("To continue, enter an admin user name and", 0.4, 0.4, w: 0.2),
                     line("password.", 0.4, 0.42), line("Password", 0.405, 0.53), line("No", 0.55, 0.65)]
        XCTAssertEqual(PasswordPromptDetector.find(in: lines)?.kind, .elevation)
        XCTAssertEqual(PasswordPromptDetector.find(in: lines + [line(#"PC\Admin"#, 0.405, 0.5)])?.user, .shown(#"PC\Admin"#))
        XCTAssertEqual(PasswordPromptDetector.find(in: lines + [line("User name", 0.405, 0.48)])?.user, .empty)
        XCTAssertNil(PasswordPromptDetector.find(in: lines.filter { $0.text != "Password" && $0.text != "password." }), "только «Да» и «Нет»")
        XCTAssertNil(PasswordPromptDetector.find(in: lines.filter { $0.text != "No" }))
    }

    /// Серую надпись в пустом поле прочитало с ошибкой или не прочитало вовсе.
    func testMisreadEmptyUserName() {
        func user(_ name: String?) -> PasswordPrompt.User? {
            PasswordPromptDetector.find(in: [line("User Account Control", 0.4, 0.2), line("Password", 0.405, 0.53), line("No", 0.55, 0.65)]
                + (name.map { [line($0, 0.405, 0.5)] } ?? []))?.user
        }
        for name in ["Usemame", "Имя пользоватепя", "м'я користувачя", "User narne"] { XCTAssertEqual(user(name), .empty, name) }
        XCTAssertEqual(user(nil), .unknown)
        XCTAssertEqual(user("Admin"), .shown("Admin"))
        XCTAssertEqual(PasswordPromptDetector.find(in: signIn([options], name: "м'я користувачя"))?.user, .empty)
        XCTAssertEqual(PasswordPromptDetector.find(in: signIn([options], name: "Kassa user"))?.user, .shown("Kassa user"))
    }

    func testSecureAttention() {
        let want = PasswordPrompt(kind: .secureAttention, user: .unknown)
        for text in ["Нажмите CTRL+ALT+DELETE, чтобы разблокировать.", "Натисніть клавіші Ctrl+Alt+Del, щоб увійти", "Press Ctrl+Alt+Delete to unlock.",
                     "Press CTRL + ALT + DELETE to log on", "Press Ctri+Alt+Delete to unlock"] {
            let ask = line(text, 0.4, 0.5, w: 0.2)
            XCTAssertEqual(PasswordPromptDetector.find(in: [ask]), want, text)
            XCTAssertEqual(PasswordPromptDetector.find(in: [ask, line("10:24", 0.45, 0.2, w: 0.1), line("четверг, 24 декабря", 0.42, 0.35, w: 0.16)]), want, text)
            XCTAssertNil(PasswordPromptDetector.find(in: [ask] + (0..<5).map { line("Строка \($0)", 0.4, 0.55 + CGFloat($0) * 0.03) }), "документ")
            XCTAssertNil(PasswordPromptDetector.find(in: [ask, line("10:24", 0.95, 0.97)]), "рабочий стол")
        }
        XCTAssertNil(PasswordPromptDetector.find(in: [line("Отправить Ctrl+Alt+Del", 0.4, 0.5, w: 0.2)]))
        XCTAssertNil(PasswordPromptDetector.find(in: [line("Press any key", 0.4, 0.5, w: 0.2)]))
    }

    func testUserMatch() {
        func match(_ screen: String, _ account: String) -> PasswordPrompt.UserMatch {
            PasswordPrompt(kind: .signIn, user: .shown(screen)).match(account: account)
        }
        XCTAssertEqual(match("Admin", "admin"), .same)
        XCTAssertEqual(match(#"KASSA\Admin"#, #".\admin"#), .same)
        XCTAssertEqual(match("Аdmin", "Admin"), .same, "кириллическая «А»")
        XCTAssertEqual(match("admin1", "adminl"), .same, "распознавание путает 1 и l")
        XCTAssertEqual(match("Администратор", "Administrator"), .same)
        XCTAssertEqual(match("Kassa", "Admin"), .different)
        XCTAssertEqual(match("Kassa", ""), .unknown)
        XCTAssertEqual(PasswordPrompt(kind: .signIn, user: .unknown).match(account: "Admin"), .unknown)
    }

    func testRejection() {
        XCTAssertTrue(PasswordPromptDetector.isRejection([line("Неверный пароль. Повторите попытку.", 0.4, 0.5)]))
        XCTAssertTrue(PasswordPromptDetector.isRejection([line("The password is incorrect. Try again.", 0.4, 0.5)]))
        XCTAssertFalse(PasswordPromptDetector.isRejection(signIn()))
    }

    /// Один запрос — одна попытка.
    func testMemory() {
        var m = PasswordOfferMemory()
        XCTAssertTrue(m.seen(at: 0))
        m.typed(at: 1)
        XCTAssertFalse(m.seen(at: 2))
        XCTAssertFalse(m.seen(at: 500), "запрос так и стоит на экране")
        m.gone(at: 501)
        XCTAssertFalse(m.seen(at: 510), "тот же запрос вернулся: пароль не подошёл")
        m.gone(at: 511)
        XCTAssertTrue(m.seen(at: 572), "новый запрос")
        m.typed(at: 573)
        m.rejected(at: 575)
        m.gone(at: 576)
        XCTAssertFalse(m.seen(at: 900))
        m.gone(at: 1100)
        XCTAssertTrue(m.seen(at: 1300))
        m.dismissed()
        XCTAssertFalse(m.seen(at: 1301))
    }

    func testClosedOfferReturnsForNextPrompt() {
        var m = PasswordOfferMemory()
        m.dismissed()
        XCTAssertFalse(m.seen(at: 1))
        m.gone(at: 2)
        XCTAssertTrue(m.seen(at: 3))
        m.rejected(at: 4)
        XCTAssertTrue(m.seen(at: 5), "человек ошибся сам — подсказка ни при чём")
    }
}
