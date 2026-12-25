import AppKit
import MURemoteConnections

/// Выдуманный экран Windows: рисуется в память, настоящий экран не снимается.
enum RemoteScreenDrawing {
    enum Lang: CaseIterable { case ru, uk, en }

    struct Words {
        let password, user, options, other, switchUser, locked, uac, ask1, ask2, more1, more2, yes, no, pin: String
    }

    static func words(_ l: Lang) -> Words {
        switch l {
        case .ru: return Words(password: "Пароль", user: "Имя пользователя", options: "Параметры входа", other: "Другой пользователь",
                               switchUser: "Сменить пользователя", locked: "Заблокировано", uac: "Контроль учетных записей",
                               ask1: "Разрешить этому приложению вносить", ask2: "изменения на вашем устройстве?",
                               more1: "Чтобы продолжить, введите имя пользователя", more2: "и пароль администратора.", yes: "Да", no: "Нет", pin: "ПИН-код")
        case .uk: return Words(password: "Пароль", user: "Ім'я користувача", options: "Параметри входу", other: "Інший користувач",
                               switchUser: "Змінити користувача", locked: "Заблоковано", uac: "Служба захисту користувачів",
                               ask1: "Дозволити цій програмі вносити зміни", ask2: "на вашому пристрої?",
                               more1: "Щоб продовжити, введіть ім'я користувача", more2: "та пароль адміністратора.", yes: "Так", no: "Ні", pin: "PIN-код")
        case .en: return Words(password: "Password", user: "User name", options: "Sign-in options", other: "Other user",
                               switchUser: "Switch User", locked: "Locked", uac: "User Account Control",
                               ask1: "Do you want to allow this app to make", ask2: "changes to your device?",
                               more1: "To continue, enter an admin user name and", more2: "password.", yes: "Yes", no: "No", pin: "PIN")
        }
    }

    static func draw(_ w: CGFloat = 1920, _ h: CGFloat = 1080, scale: CGFloat = 1, back: NSColor = NSColor(red: 0.1, green: 0.25, blue: 0.45, alpha: 1),
                     _ body: () -> Void) -> CGImage {
        let c = CGContext(data: nil, width: Int(w * scale), height: Int(h * scale), bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: scale, y: scale)
        c.translateBy(x: 0, y: h)
        c.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        box(0, 0, w, h, back)
        body()
        return c.makeImage()!
    }

    static func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: NSColor) {
        color.setFill()
        NSRect(x: x, y: y, width: w, height: h).fill()
    }

    /// `center` — x это середина строки.
    static func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 15, _ color: NSColor = .white, center: Bool = false) {
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color]
        let shift = center ? (s as NSString).size(withAttributes: a).width / 2 : 0
        (s as NSString).draw(at: NSPoint(x: x - shift, y: y), withAttributes: a)
    }

    /// Вход и блокировка Windows 10/11. `user: nil` — «Другой пользователь» с двумя полями.
    static func signIn(_ l: Lang, user: String?, typedUser: String? = nil, options: Bool = true, scale: CGFloat = 1, pin: Bool = false) -> CGImage {
        let t = words(l)
        return draw(scale: scale) {
            box(870, 330, 180, 180, NSColor(white: 0.8, alpha: 1))
            text(user ?? t.other, 960, 530, 40, center: true)
            var y: CGFloat = 610
            if user == nil {
                box(815, y, 290, 36, .white)
                text(typedUser ?? t.user, 827, y + 8, 15, typedUser == nil ? .darkGray : .black)
                y += 46
            }
            box(815, y, 290, 36, .white)
            text(pin ? t.pin : t.password, 827, y + 8, 15, .darkGray)
            if options { text(t.options, 960, y + 70, 15, center: true) }
            text("Kassa", 90, 960, 18)
            text("ENG", 1700, 1020, 14)
        }
    }

    /// Windows 7: имя, «Заблокировано», поле и «Сменить пользователя».
    static func windows7(_ l: Lang, user: String, locked: Bool) -> CGImage {
        let t = words(l)
        return draw(1280, 1024) {
            box(577, 330, 126, 126, NSColor(white: 0.8, alpha: 1))
            text(user, 640, 480, 24, center: true)
            if locked { text(t.locked, 640, 515, 15, center: true) }
            box(527, 545, 226, 28, .white)
            text(t.password, 535, 550, 14, .gray)
            box(560, 630, 160, 30, NSColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1))
            text(t.switchUser, 640, 636, 14, center: true)
            text("Windows 7", 640, 940, 26, center: true)
            text("EN", 30, 20, 14)
        }
    }

    static func desktop() {
        box(60, 60, 1300, 850, .white)
        for r in 0..<34 { for k in 0..<7 {
            text(["Заказ", "Склад", "Order", "Рахунок", "Готово", "Total", "Дата"][(r + k) % 7] + " \(r * 37 + k * 11)",
                 80 + CGFloat(k) * 180, 80 + CGFloat(r) * 24, 13, .black)
        } }
        box(0, 1040, 1920, 40, .black)
        text("10:24", 1840, 1044, 12)
    }

    /// Запрос прав. `user: nil` — поле имени пустое; `password: false` — только «Да» и «Нет».
    static func elevation(_ l: Lang, user: String?, password: Bool = true, scale: CGFloat = 1) -> CGImage {
        let t = words(l), x: CGFloat = 732, y: CGFloat = 240
        return draw(scale: scale) {
            desktop()
            box(x, y, 456, 520, NSColor(white: 0.97, alpha: 1))
            box(x, y, 456, 96, NSColor(red: 0.6, green: 0.8, blue: 0.95, alpha: 1))
            text(t.uac, x + 20, y + 10, 13, .black)
            text(t.ask1, x + 20, y + 34, 18, .black)
            text(t.ask2, x + 20, y + 58, 18, .black)
            text("Setup.exe", x + 20, y + 120, 16, .black)
            if password {
                text(t.more1, x + 20, y + 200, 14, .black)
                text(t.more2, x + 20, y + 222, 14, .black)
                box(x + 20, y + 270, 400, 36, .white)
                text(user ?? t.user, x + 30, y + 278, 14, user == nil ? .gray : .black)
                box(x + 20, y + 320, 400, 36, .white)
                text(t.password, x + 30, y + 328, 14, .gray)
            }
            for (i, s) in [t.yes, t.no].enumerated() {
                box(x + 20 + CGFloat(i) * 210, y + 440, 200, 36, .lightGray)
                text(s, x + 120 + CGFloat(i) * 210, y + 448, 14, .black, center: true)
            }
        }
    }

    /// Форма входа на сайте: `fullScreen` — без вкладок и панели задач; `button: false` — кнопку распознавание иногда теряет.
    static func webForm(fullScreen: Bool, button: Bool = true) -> CGImage {
        draw(back: NSColor(white: 0.95, alpha: 1)) {
            if !fullScreen {
                text("Личный кабинет", 40, 12, 14, .black)
                text("https://cabinet.example.com/login", 200, 48, 14, .black)
                box(0, 1040, 1920, 40, .black)
                text("10:24", 1840, 1044, 12)
            }
            box(760, 300, 400, 420, .white)
            text("Admin", 960, 340, 30, .black, center: true)
            box(800, 440, 320, 40, NSColor(white: 0.9, alpha: 1))
            text("Пароль", 812, 450, 15, .gray)
            box(800, 520, 320, 40, .blue)
            if button { text("Войти", 960, 530, 16, .white, center: true) }
        }
    }

    /// Окно программы с полем пароля поверх рабочего стола.
    static func appDialog() -> CGImage {
        draw {
            desktop()
            box(700, 380, 460, 260, .white)
            text("Безопасность Windows", 720, 395, 13, .black)
            text("Admin", 930, 450, 18, .black, center: true)
            text("Пароль", 830, 500, 14, .gray)
            text("ОК", 800, 590, 14, .black)
            text("Отмена", 1000, 590, 14, .black)
        }
    }

    /// «Нажмите Ctrl+Alt+Del» перед входом.
    static func secureAttention(_ l: Lang) -> CGImage {
        let ask = [Lang.ru: "Нажмите CTRL+ALT+DELETE, чтобы разблокировать", .uk: "Натисніть Ctrl+Alt+Delete, щоб розблокувати",
                   .en: "Press Ctrl+Alt+Delete to unlock"][l]!
        return draw {
            text("10:24", 960, 250, 120, center: true)
            text("24.12", 960, 400, 40, center: true)
            text(ask, 960, 700, 24, center: true)
        }
    }

    /// Вход с кнопкой «Сменить пользователя», языком и значками в углу.
    static func signInSwitchUser(_ l: Lang, user: String) -> CGImage {
        let t = words(l)
        return draw {
            box(870, 330, 180, 180, NSColor(white: 0.8, alpha: 1))
            text(user, 960, 530, 40, center: true)
            box(815, 610, 290, 36, .white)
            text(t.password, 827, 618, 15, .darkGray)
            text(t.switchUser, 960, 700, 15, center: true)
            text(l == .uk ? "УКР" : l == .ru ? "РУС" : "ENG", 1690, 1020, 15)
            NSColor.white.setStroke()
            for x in [1770, 1830] as [CGFloat] { NSBezierPath(ovalIn: NSRect(x: x, y: 1020, width: 20, height: 20)).stroke() }
        }
    }

    /// Окно программы больше картинки: вокруг неё ровные поля, сверху — панель самой программы.
    static func windowed(_ screen: CGImage, _ program: RemoteProgram, width: CGFloat = 2400, height: CGFloat = 1500, scale: CGFloat = 0.85) -> CGImage {
        let back = program == .teamViewer ? NSColor.black : NSColor(white: 0.12, alpha: 1)
        return draw(width, height, back: back) {
            box(0, 0, width, 56, NSColor(white: 0.9, alpha: 1))
            text("KASSA-2", width / 2, 18, 15, .black, center: true)
            let labels = ["Действия", "Просмотр", "Общение", "Файлы"]
            if program == .anyDesk { box(0, 56, width, 44, NSColor(white: 0.85, alpha: 1)) }
            for (i, label) in labels.enumerated() { text(label, width / 2 - 200 + CGFloat(i) * 110, 68, 15, program == .anyDesk ? .black : .white) }
            let w = CGFloat(screen.width) * scale, h = CGFloat(screen.height) * scale
            let rect = NSRect(x: (width - w) / 2, y: (height - h) / 2 + 28, width: w, height: h)
            NSImage(cgImage: screen, size: rect.size).draw(in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    static func lockCurtain() -> CGImage {
        draw { text("10:24", 960, 250, 120, center: true); text("четверг, 24 декабря", 960, 400, 40, center: true) }
    }

    static func desktopOnly() -> CGImage { draw { desktop() } }

    static func article() -> CGImage {
        draw(back: .white) {
            text("Экран входа Windows: имя, поле «Пароль» и «Параметры входа»", 100, 100, 24, .black)
            text("Пароль", 900, 560, 15, .black)
            text("Введите пароль администратора в окне «Контроль учетных записей».", 700, 600, 15, .black)
            text("Admin", 900, 520, 15, .black)
            text("Параметры входа", 900, 640, 15, .black)
            for i in 0..<12 { text("Строка статьи номер \(i) о настройке компьютера", 100, 160 + CGFloat(i) * 26, 15, .black) }
        }
    }
}
