import Foundation

/// Всё, что Mac знает об одном ПК, — для строки меню и страницы «Windows-ПК». Собирает приложение из MU Link
/// (`status` §6.6) и проверки порта 3389; модуль от MU Link не зависит.
package struct PCRemoteInfo: Equatable, Identifiable, Sendable {
    package enum Link: Equatable, Sendable {
        case notPaired
        case connecting
        case online
        /// Нет связи; `since` — с какого момента (nil — с запуска Mac Utils).
        case offline(since: Date?)
    }

    package struct Session: Equatable, Sendable {
        package enum Kind: Equatable, Sendable { case console, rdp, unknown }
        package enum State: Equatable, Sendable { case active, locked, disconnected, unknown }
        package var kind: Kind
        package var state: State
        /// RDP открыт с этого Mac.
        package var fromThisMac: Bool
        /// Имя клиента RDP (с другого компьютера).
        package var client: String
        /// Буфер переносит RDP — общий буфер MU Link на паузе.
        package var clipboardViaRDP: Bool
        package init(kind: Kind, state: State, fromThisMac: Bool = false, client: String = "", clipboardViaRDP: Bool = false) {
            self.kind = kind; self.state = state; self.fromThisMac = fromThisMac; self.client = client; self.clipboardViaRDP = clipboardViaRDP
        }
    }

    package enum Power: Equatable, Sendable {
        case ac
        case battery(percent: Int?)
    }

    package var id: String
    package var name: String
    /// Адрес ПК (Tailscale или LAN).
    package var host: String?
    /// Имя приложения на ПК из `hello.app` («MU Station»).
    package var appName: String?
    package var link: Link
    /// Порт RDP 3389 отвечает; nil — ещё не проверяли.
    package var rdpPort: Bool?
    package var session: Session?
    package var cpu: Int?
    package var mem: Int?
    /// Версия скачанного обновления приложения ПК.
    package var updatePending: String?
    /// Сколько работает Windows, секунды.
    package var uptime: Int?
    package var power: Power?
    /// Когда пришёл последний `status` — для «последнее, 3 ч назад» без связи.
    package var statusAt: Date?

    package init(id: String, name: String, host: String? = nil, appName: String? = nil, link: Link = .notPaired, rdpPort: Bool? = nil,
                 session: Session? = nil, cpu: Int? = nil, mem: Int? = nil, updatePending: String? = nil, uptime: Int? = nil,
                 power: Power? = nil, statusAt: Date? = nil) {
        self.id = id; self.name = name; self.host = host; self.appName = appName; self.link = link; self.rdpPort = rdpPort
        self.session = session; self.cpu = cpu; self.mem = mem; self.updatePending = updatePending; self.uptime = uptime
        self.power = power; self.statusAt = statusAt
    }

    /// ПК в сети: на связи MU Link или отвечает порт RDP.
    package var isReachable: Bool { link == .online || rdpPort == true }

    /// «Буфер — через RDP»: сеанс RDP с этого Mac переносит буфер сам.
    package var clipboardViaRDP: Bool { link == .online && session?.clipboardViaRDP == true }

    /// RDP с этого Mac уже открыт.
    package var rdpFromThisMac: Bool { link == .online && session?.kind == .rdp && session?.fromThisMac == true && session?.state == .active }
}

/// Строки состояния ПК (макет «f) Mac»): «в сети · RDP с этого Mac · работает 12 дн» и
/// «Процессор 4 % · память 38 % · ждёт обновления». Старый ПК без полей §6.6 — строка короче, без ошибок.
package enum PCRemoteText {
    /// Первая строка: в сети / не в сети, сеанс, время работы.
    package static func headline(_ pc: PCRemoteInfo, now: Date = Date()) -> String {
        var parts: [String] = []
        switch pc.link {
        case .notPaired:
            parts.append(pc.rdpPort == true ? L("в сети") : L("не связан"))
        case .connecting:
            parts.append(pc.rdpPort == true ? L("в сети") : L("подключаюсь…"))
        case .online:
            parts.append(L("в сети"))
            if let session = pc.session.flatMap(sessionText) { parts.append(session) }
            if let uptime = pc.uptime, uptime > 0 { parts.append(L("работает %@", duration(uptime))) }
        case .offline(let since):
            if pc.rdpPort == true {
                // Порт RDP отвечает, а приложения нет: чаще всего никто не вошёл, но так же выглядят упавшее
                // приложение и закрытый брандмауэром порт MU Link — пишем то, что знаем точно.
                parts.append(L("в сети"))
                parts.append(L("приложение ПК не отвечает"))
            } else if let since, now.timeIntervalSince(since) >= 60 {
                parts.append(L("не в сети %@", duration(Int(now.timeIntervalSince(since)))))
            } else {
                parts.append(L("не в сети"))
            }
        }
        return parts.joined(separator: " · ")
    }

    /// Вторая строка: нагрузка, обновление, ДБЖ, RDP недоступен. Пусто — строки нет.
    package static func detail(_ pc: PCRemoteInfo, now: Date = Date()) -> String {
        var parts: [String] = []
        let online = pc.link == .online
        if online {
            if let cpu = pc.cpu { parts.append(L("Процессор %lld %%", cpu)) }
            if let mem = pc.mem { parts.append(L("память %lld %%", mem)) }
            if pc.updatePending != nil { parts.append(L("ждёт обновления")) }
        }
        if let power = pc.power {
            var text: String
            switch power {
            case .ac: text = L("ДБЖ: от сети")
            case .battery(let percent?): text = L("ДБЖ: от батареи, %lld %%", percent)
            case .battery(nil): text = L("ДБЖ: от батареи")
            }
            if !online, let at = pc.statusAt {
                text += " " + L("(последнее, %@ назад)", duration(max(60, Int(now.timeIntervalSince(at)))))
            }
            // «ДБЖ:» и состояние — одной строкой, без переноса после двоеточия.
            parts.append(text.replacingOccurrences(of: ": ", with: ":\u{00A0}"))
        }
        if pc.rdpPort == false, pc.link != .notPaired || pc.host != nil { parts.append(L("RDP недоступен")) }
        return parts.joined(separator: " · ")
    }

    static func sessionText(_ s: PCRemoteInfo.Session) -> String? {
        switch (s.kind, s.state) {
        case (_, .disconnected): return L("сеанс отключён")
        case (_, .locked): return L("заблокирован")
        case (.rdp, _):
            if s.fromThisMac { return L("RDP с этого Mac") }
            return s.client.isEmpty ? L("RDP с другого компьютера") : L("RDP с %@", s.client)
        case (.console, _): return L("вход за самим ПК")
        case (.unknown, _): return nil
        }
    }

    /// 12 дн · 5 ч · 20 мин — сокращения, без форм числа.
    package static func duration(_ seconds: Int) -> String {
        let minutes = max(1, seconds / 60)
        if minutes < 60 { return L("%lld мин", minutes) }
        let hours = minutes / 60
        if hours < 48 { return L("%lld ч", hours) }
        return L("%lld дн", hours / 24)
    }
}

// MARK: - Подписи для приложения (горячая клавиша, палитра ⌃⌥⌘K, новый ПК)

extension PCRemoteText {
    /// Название ⌃⌥⌘R в «Горячих клавишах».
    package static var hotKeyTitle: String { L("Подключиться к ПК по RDP") }
    /// Имя ПК, который добавили, но ещё не связали.
    package static var newPCName: String { L("Новый ПК") }
    /// Строка палитры ⌃⌥⌘K.
    package static func paletteTitle(_ name: String) -> String { L("Подключиться к «%@»", name) }
    package static func paletteSubtitle(_ preset: RDPPreset) -> String { L("RDP в Windows App · %@", preset.title) }
    /// Слова поиска строки палитры: латиницей — всегда, остальное — на языке интерфейса (плюс имя ПК — добавляет приложение).
    package static var paletteKeywords: [String] {
        ["rdp", "windows app", "connect", "remote desktop", "pc", L("Подключиться"), L("Windows-ПК")]
    }
}
