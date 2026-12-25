import CoreGraphics
import Foundation

/// Строка, прочитанная с картинки сеанса. `box` — доли картинки, начало — левый верхний угол.
public struct ScreenLine: Equatable, Sendable {
    public let text: String
    public let box: CGRect

    public init(_ text: String, _ box: CGRect) {
        self.text = text
        self.box = box
    }
}

/// Windows на удалённом экране ждёт пароль учётной записи.
public struct PasswordPrompt: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Экран входа или заблокированный экран.
        case signIn
        /// Запрос прав администратора («Контроль учетных записей»).
        case elevation
        /// «Нажмите Ctrl+Alt+Del»: поле пароля появится после этого.
        case secureAttention
    }

    public enum User: Equatable, Sendable {
        case shown(String)
        /// Поле имени пустое: курсор, скорее всего, в нём, и пароль был бы виден открытым текстом.
        case empty
        case unknown
    }

    /// Тот ли пользователь на экране, чей пароль в записи.
    public enum UserMatch: Equatable, Sendable { case same, different, unknown }

    public let kind: Kind
    public let user: User

    public init(kind: Kind, user: User) {
        self.kind = kind
        self.user = user
    }

    /// `account` — логин из записи. На экране входа может стоять полное имя, поэтому «другой» — повод предупредить, а не отказ.
    public func match(account: String) -> UserMatch {
        guard case .shown(let name) = user else { return .unknown }
        let a = Self.login(account), b = Self.login(name)
        guard !a.isEmpty, !b.isEmpty else { return .unknown }
        return a == b || (Self.builtInAdmin.contains(a) && Self.builtInAdmin.contains(b)) ? .same : .different
    }

    /// Встроенная учётка называется на языке Windows.
    private static let builtInAdmin = Set(["administrator", "администратор", "адміністратор"].map(login)) // l10n: data

    /// Имя без домена и компьютера: `PC\user`, `.\user`, `user@domain`. Знаки, которые распознавание путает, — одинаковы.
    private static func login(_ text: String) -> String {
        var name = Substring(PasswordPromptDetector.fold(text))
        if let slash = name.lastIndex(of: "\\") { name = name[name.index(after: slash)...] }
        if let at = name.firstIndex(of: "@") { name = name[..<at] }
        return String(name.compactMap { c in c == " " ? nil : c == "0" ? "о" : c == "1" || c == "l" ? "і" : c }) // l10n: data
    }

    /// Тот же запрос при повторном взгляде.
    public func isSame(as other: PasswordPrompt) -> Bool {
        guard kind == other.kind else { return false }
        if case .shown(let a) = user, case .shown(let b) = other.user { return Self.login(a) == Self.login(b) }
        return user == other.user
    }
}

/// Узнаёт запрос пароля Windows 7/10/11 (ru/uk/en) по расположению строк. Ошибаться можно только в сторону «не вижу»:
/// веб-форма, окно программы или ПИН-код — не запрос. Поддельную картинку от настоящей не отличить.
public enum PasswordPromptDetector {
    /// Похожие латинские и кириллические буквы — одна: распознавание читает «Ні» как «Hi».
    private static let lookalikes: [Character: Character] = [ // l10n: data
        "a": "а", "e": "е", "o": "о", "p": "р", "c": "с", "x": "х", "y": "у", "i": "і", "h": "н", "k": "к", "m": "м", "t": "т", "b": "в", // l10n: data
        "ё": "е", "ʼ": "'", "’": "'", "`": "'", // l10n: data
    ]

    static func fold(_ text: String) -> String {
        let mapped = text.lowercased().map { lookalikes[$0] ?? $0 }
        let kept = mapped.map { $0.isLetter || $0.isNumber || "'\\.@-_:".contains($0) ? $0 : " " }
        return String(kept).split(separator: " ").joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ".:-_' "))
    }

    private static func set(_ words: String...) -> Set<String> { Set(words.map(fold)) }

    // l10n: data — надписи Windows
    private static let password = set("Пароль", "Password") // l10n: data
    private static let userName = set("Имя пользователя", "Ім'я користувача", "User name", "Username") // l10n: data
    private static let yes = set("Да", "Так", "Yes"), no = set("Нет", "Ні", "No") // l10n: data
    private static let elevation = set("Контроль учетных записей", "Контроль учетных записей пользователей", "Служба захисту користувачів", // l10n: data
                                       "Контроль облікових записів", "Контроль облікових записів користувачів", // l10n: data
                                       "Керування обліковими записами користувачів", "User Account Control") // l10n: data
    /// Начало крупного вопроса под заголовком: сам заголовок мелкий и на уменьшенной картинке не читается.
    private static let questions = ["Разрешить этому приложению", "Разрешить следующей программе", "Дозволити цій програмі", // l10n: data
                                    "Дозволити наступній програмі", "Дозволити цьому застосунку", "Do you want to allow"].map(fold) // l10n: data
    private static let otherUser = set("Другой пользователь", "Інший користувач", "Other user") // l10n: data
    private static let locked = set("Заблокировано", "Заблокирован", "Заблоковано", "Locked") // l10n: data
    /// Есть только на экране входа Windows.
    private static let signInOnly = set("Параметры входа", "Параметри входу", "Sign-in options", "Сменить пользователя", // l10n: data
                                        "Змінити користувача", "Switch user").union(otherUser).union(locked) // l10n: data
    /// Язык ввода в правом нижнем углу.
    private static let inputLanguages = set("ENG", "РУС", "УКР", "EN", "RU", "UK", "РУ") // l10n: data
    private static let domainPrefixes = ["Вход в:", "Вхід до:", "Вхід у:", "Sign in to:", "Log on to:"].map(fold) // l10n: data
    /// Бывают на экране входа, но не только на нём.
    private static let neutral = set("Забыли пароль?", "Я не помню свой пароль", "Забули пароль?", "I forgot my password", "Reset password", // l10n: data
                                     "Сбросить пароль", "Скинути пароль", "Как войти в другой домен?", "How do I sign in to another domain?") // l10n: data
    /// Кнопки и надписи веб-форм и окон программ: у экрана входа Windows вместо кнопки стрелка.
    private static let notWindows = set("Войти", "Вход", "Увійти", "Вхід", "Sign in", "Log in", "Login", "Sign up", "Регистрация", // l10n: data
                                        "Зарегистрироваться", "Реєстрація", "Зареєструватися", "Запомнить меня", "Запам'ятати мене", // l10n: data
                                        "Remember me", "E-mail", "Email", "Электронная почта", "Електронна пошта", "Телефон", // l10n: data
                                        "Отмена", "Скасувати", "Cancel", "Подключить", "Підключити", "Connect", "Далее", "Далі", "Next", // l10n: data
                                        "Продолжить", "Продовжити", "Continue", "Submit") // l10n: data
    private static let pressVerbs = ["Нажмите", "Натисніть", "Press"].map(fold) // l10n: data
    private static let ctrlAltDel = plain(fold("ctrlaltdel"))
    /// Только буквы; «l» распознавание путает с «i».
    private static func plain(_ key: String) -> String { String(key.filter(\.isLetter).map { $0 == "l" ? "і" : $0 }) } // l10n: data
    private static let rejections = ["Неверный пароль", "Неправильный пароль", "Неверное имя пользователя или пароль", // l10n: data
                                     "Неправильний пароль", "Неправильне ім'я користувача або пароль", // l10n: data
                                     "password is incorrect", "Incorrect password"].map(fold)

    private struct Item {
        let text: String
        let key: String
        let box: CGRect
    }

    /// `top` — доля картинки сверху, занятая заголовком и панелью самой программы.
    public static func find(in lines: [ScreenLine], top: CGFloat = 0) -> PasswordPrompt? {
        let items = lines.filter { $0.box.midY > top }.map { Item(text: $0.text, key: fold($0.text), box: $0.box) }.filter { !$0.key.isEmpty }
        return elevation(items) ?? signIn(items) ?? secureAttention(items)
    }

    /// Windows ответила, что пароль не подошёл.
    public static func isRejection(_ lines: [ScreenLine]) -> Bool {
        lines.contains { line in rejections.contains { fold(line.text).contains($0) } }
    }

    /// Заголовок отдельной строкой, под ним в той же колонке — отдельные строки «Пароль» и «Да» или «Нет» (одну из двух коротких
    /// надписей распознавание теряет).
    private static func elevation(_ items: [Item]) -> PasswordPrompt? {
        for head in items where elevation.contains(head.key) || questions.contains(where: { head.key.hasPrefix($0) }) {
            // Сверху вниз: последняя строка «Пароль» — поле, а не конец пояснения («…name and password.»).
            let column = items.sorted { $0.box.midY < $1.box.midY }.filter { $0.box.minY > head.box.minY && $0.box.minX > head.box.minX - 0.03 && $0.box.maxX < head.box.minX + 0.5 }
            guard let field = column.last(where: { password.contains($0.key) }),
                  column.contains(where: { (yes.contains($0.key) || no.contains($0.key)) && $0.box.minY > field.box.maxY })
            else { continue }
            let above = column.filter { $0.box.midY < field.box.minY }
            if above.contains(where: { isLike($0.key, userName) }) { return PasswordPrompt(kind: .elevation, user: .empty) }
            // Имя вплотную над полем: одно слово или `ПК\имя`. Иначе это конец пояснения.
            let near = above.filter { field.box.minY - $0.box.maxY < 0.05 && abs($0.box.minX - field.box.minX) < 0.02 }.max { $0.box.midY < $1.box.midY }
            guard let near, near.key.contains("\\") || !near.text.contains(where: { $0 == " " || $0 == "." || $0 == "," }) else {
                return PasswordPrompt(kind: .elevation, user: .unknown)
            }
            return PasswordPrompt(kind: .elevation, user: .shown(near.text))
        }
        return nil
    }

    /// Посередине почти пустого экрана — имя, под ним поле «Пароль».
    private static func signIn(_ items: [Item]) -> PasswordPrompt? {
        let fields = items.filter { password.contains($0.key) }
        guard fields.count == 1, let field = fields.first,
              (0.3...0.7).contains(field.box.midX), (0.35...0.85).contains(field.box.midY),
              !items.contains(where: { notWindows.contains($0.key) || isClock($0) }) else { return nil }

        let name = items.filter { i in
            let gap = field.box.minY - i.box.maxY
            return gap > -0.005 && gap < 0.14 && (-0.05...0.2).contains(i.box.midX - field.box.midX) && !locked.contains(i.key)
        }.max { $0.box.midY < $1.box.midY }
        guard let name else { return nil }

        let known = items.contains { isSignInOnly($0.key) }
        let extra = items.filter { i in
            i.box != field.box && i.box != name.box && !isSignInOnly(i.key) && !neutral.contains(i.key) && !userName.contains(i.key)
                && !(i.box.midY > 0.75 && (i.box.midX < 0.3 || i.box.midX > 0.7)) // список пользователей и язык ввода
        }
        // Нужен явный признак Windows: имя и поле бывают и на сайте, а его кнопку распознавание может потерять.
        // Язык ввода слабее надписи — с ним кроме имени и поля не должно быть ничего.
        guard known ? extra.count <= 3 : extra.isEmpty && items.contains(where: isInputLanguage) else { return nil }

        if isLike(name.key, userName) || isLike(name.key, otherUser) { return PasswordPrompt(kind: .signIn, user: .empty) }
        return PasswordPrompt(kind: .signIn, user: .shown(name.text))
    }

    /// «Нажмите CTRL+ALT+DELETE, чтобы разблокировать» по середине почти пустого экрана.
    private static func secureAttention(_ items: [Item]) -> PasswordPrompt? {
        let asks = items.filter { i in
            let letters = plain(i.key)
            return pressVerbs.contains { i.key.hasPrefix($0) } && letters.contains(ctrlAltDel) && i.key.count < 90
        }
        guard asks.count == 1, let ask = asks.first, (0.3...0.7).contains(ask.box.midX),
              !items.contains(where: { password.contains($0.key) || notWindows.contains($0.key) || isClock($0) }) else { return nil }
        // Часы с датой на шторке, имя, язык ввода. Больше — это документ или страница о Windows.
        let extra = items.filter { $0.box != ask.box && !isSignInOnly($0.key) && !($0.box.midY > 0.75 && ($0.box.midX < 0.3 || $0.box.midX > 0.7)) }
        return extra.count <= 3 ? PasswordPrompt(kind: .secureAttention, user: .unknown) : nil
    }

    /// Надпись с парой неверно прочитанных букв («Usemame»): принять её за имя пользователя нельзя — поле на деле пустое.
    private static func isLike(_ key: String, _ words: Set<String>) -> Bool {
        words.contains { word in
            let limit = max(1, word.count / 4)
            return abs(word.count - key.count) <= limit && distance(Array(word), Array(key)) <= limit
        }
    }

    /// Расстояние Левенштейна.
    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in a.indices {
            var diagonal = row[0]
            row[0] = i + 1
            for j in b.indices {
                let next = min(row[j] + 1, row[j + 1] + 1, diagonal + (a[i] == b[j] ? 0 : 1))
                diagonal = row[j + 1]
                row[j + 1] = next
            }
        }
        return row[b.count]
    }

    private static func isSignInOnly(_ key: String) -> Bool {
        signInOnly.contains(key) || domainPrefixes.contains { key.hasPrefix($0 + " ") || key.hasPrefix($0 + ":") || key == $0 }
    }

    /// «ENG» или «ENG US» в правом нижнем углу.
    private static func isInputLanguage(_ i: Item) -> Bool {
        i.box.midY > 0.85 && i.box.midX > 0.7 && i.key.split(separator: " ").count <= 2
            && i.key.split(separator: " ").first.map { inputLanguages.contains(String($0)) } == true
    }

    /// Часы в углу — это панель задач, а не экран входа.
    private static func isClock(_ i: Item) -> Bool {
        i.box.midY > 0.85 && i.box.midX > 0.7 && i.key.range(of: #"\b\d{1,2}:\d{2}"#, options: .regularExpression) != nil
    }
}

/// Когда подсказку можно показать снова. Один запрос — одна попытка: повторы с неверным паролем заблокировали бы учётную запись.
public struct PasswordOfferMemory: Equatable, Sendable {
    /// Секунды тишины после ввода и после отказа Windows.
    public static let afterTyping: TimeInterval = 60
    public static let afterRejection: TimeInterval = 600

    private var quietUntil: TimeInterval = -.infinity
    private var skipThis = false

    public init() {}

    /// Запрос на экране. false — не предлагать.
    public mutating func seen(at now: TimeInterval) -> Bool {
        if now < quietUntil { skipThis = true }
        return !skipThis
    }

    public mutating func gone(at now: TimeInterval) {
        guard skipThis else { return }
        skipThis = false
        if quietUntil > -.infinity { quietUntil = max(quietUntil, now + Self.afterTyping) }
    }

    public mutating func typed(at now: TimeInterval) {
        skipThis = true
        quietUntil = max(quietUntil, now + Self.afterTyping)
    }

    public mutating func rejected(at now: TimeInterval) {
        guard quietUntil > -.infinity else { return }
        quietUntil = now + Self.afterRejection
    }

    /// Человек закрыл подсказку: для этого запроса — больше не показывать.
    public mutating func dismissed() { skipThis = true }
}
