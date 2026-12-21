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
        /// Сколько секунд без ввода в этом сеансе (`idleSec`, §6.6); nil — неизвестно.
        package var idleSec: Int?
        package init(kind: Kind, state: State, fromThisMac: Bool = false, client: String = "", clipboardViaRDP: Bool = false,
                     idleSec: Int? = nil) {
            self.kind = kind; self.state = state; self.fromThisMac = fromThisMac; self.client = client; self.clipboardViaRDP = clipboardViaRDP
            self.idleSec = idleSec
        }
    }

    package enum Power: Equatable, Sendable {
        case ac
        case battery(percent: Int?)
    }

    /// Событие ПК для строки в меню (этап ④, «Уведомления ПК»): Mac выводит его сам из `status` — обновление
    /// поставлено, ДБЖ, RDP отключился. Хранятся сутки, только на Mac, в памяти.
    package struct Event: Equatable, Sendable {
        package enum Kind: Equatable, Sendable {
            /// Приложение ПК обновилось: имя и новая версия.
            case updated(app: String, version: String)
            /// ДБЖ: пропал свет, ПК от батареи.
            case onBattery(percent: Int?)
            /// ДБЖ: свет вернулся.
            case backOnAC
            /// RDP отключился, сеанс живёт без экрана.
            case rdpDisconnected
        }
        package var kind: Kind
        package var at: Date
        package init(_ kind: Kind, at: Date) { self.kind = kind; self.at = at }
    }

    /// «Разбудить» (Wake-on-LAN, §6.7) — для ПК не в сети.
    package enum Wake: Equatable, Sendable {
        /// Mac в той же сети, что ПК, — можно будить.
        case ready
        /// Mac в другой сети (или только через Tailscale) — широковещание туда не дойдёт.
        case otherNetwork
        /// ПК ещё не прислал MAC-адрес (приложение на ПК без «Разбудить»).
        case noAddress
        /// Пакет отправлен, ждём ПК.
        case waking(since: Date)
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
    /// nil — ПК не связан по MU Link: будить некого.
    package var wake: Wake?
    /// Последние события ПК, новые сверху (не больше трёх, за сутки).
    package var events: [Event] = []
    /// Перезагрузка, выключение и сон с Mac (§6.8): nil — ПК не на связи (кнопки ⏻ нет).
    package var powerSupport: PCPowerSupport?
    /// «Заблокировать» в меню ⏻ (`lock` — давно в протоколе).
    package var canLock = false
    /// Что с ПК после команды питания с этого Mac.
    package var powerState: PCPowerState?

    package init(id: String, name: String, host: String? = nil, appName: String? = nil, link: Link = .notPaired, rdpPort: Bool? = nil,
                 session: Session? = nil, cpu: Int? = nil, mem: Int? = nil, updatePending: String? = nil, uptime: Int? = nil,
                 power: Power? = nil, statusAt: Date? = nil, wake: Wake? = nil) {
        self.id = id; self.name = name; self.host = host; self.appName = appName; self.link = link; self.rdpPort = rdpPort
        self.session = session; self.cpu = cpu; self.mem = mem; self.updatePending = updatePending; self.uptime = uptime
        self.power = power; self.statusAt = statusAt; self.wake = wake
    }

    /// Показать «Разбудить»: ПК не в сети, а MU Link с ним связан.
    package var showsWake: Bool { !isReachable && wake != nil && link != .notPaired }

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
        if let power = powerText(pc, now: now) { parts.append(power) }
        if let rdp = rdpText(pc) { parts.append(rdp) }
        return parts.joined(separator: " · ")
    }

    /// ДБЖ ПК: «ДБЖ: от сети» / «ДБЖ: от батареи, 64 %», у ПК без связи — с давностью; nil — ДБЖ нет.
    package static func powerText(_ pc: PCRemoteInfo, now: Date = Date()) -> String? {
        guard let power = pc.power else { return nil }
        var text: String
        switch power {
        case .ac: text = L("ДБЖ: от сети")
        case .battery(let percent?): text = L("ДБЖ: от батареи, %lld %%", percent)
        case .battery(nil): text = L("ДБЖ: от батареи")
        }
        if pc.link != .online, let at = pc.statusAt {
            text += " " + L("(последнее, %@ назад)", duration(max(60, Int(now.timeIntervalSince(at)))))
        }
        // «ДБЖ:» и состояние — одной строкой, без переноса после двоеточия.
        return text.replacingOccurrences(of: ": ", with: ":\u{00A0}")
    }

    /// «RDP недоступен» — порт 3389 не отвечает у ПК, о котором что-то известно.
    package static func rdpText(_ pc: PCRemoteInfo) -> String? {
        pc.rdpPort == false && (pc.link != .notPaired || pc.host != nil) ? L("RDP недоступен") : nil
    }

    /// Подпись у «Разбудить».
    package static func wakeHint(_ wake: PCRemoteInfo.Wake) -> String {
        switch wake {
        case .ready: return L("Работает, только когда Mac в той же сети, что ПК")
        case .otherNetwork: return L("Mac не в той же сети, что ПК — через Tailscale не разбудить")
        case .noAddress: return L("ПК ещё не сообщил MAC-адрес — обновите приложение на ПК")
        case .waking: return L("Пакет отправлен — ждём ПК до 2 мин")
        }
    }

    /// Строка события: «Обновление поставлено: MU Station 1.5.0».
    package static func eventText(_ e: PCRemoteInfo.Event) -> String {
        switch e.kind {
        case let .updated(app, version): return L("Обновление поставлено: %@ %@", app, version)
        case .onBattery(let percent?): return L("ДБЖ: пропал свет, от батареи %lld %%", percent)
        case .onBattery(nil): return L("ДБЖ: пропал свет, ПК от батареи")
        case .backOnAC: return L("ДБЖ: свет вернулся")
        case .rdpDisconnected: return L("RDP отключился — сеанс живёт без экрана")
        }
    }

    /// Время события: «09:12» сегодня, «вчера» — вчера.
    package static func eventTime(_ at: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(at, inSameDayAs: now) {
            let f = DateFormatter()
            f.calendar = calendar; f.timeZone = calendar.timeZone
            f.dateFormat = "HH:mm"
            return f.string(from: at)
        }
        return L("вчера")
    }

    /// Тост: «На «Мини-ПК» поставлено обновление MU Station 1.5.0».
    package static func updatedToast(_ name: String, app: String, version: String) -> String {
        L("На «%@» поставлено обновление %@ %@", name, app, version)
    }

    package static func wakeSent(_ name: String) -> String { L("Будим «%@» — ждём до 2 мин", name) }
    package static func wokeUp(_ name: String) -> String { L("«%@» проснулся", name) }
    /// Сеть с тем же адресом (192.168.1.0/24 есть почти везде) — тоже «та же»: сначала — что Mac дома, потом BIOS.
    /// Пакет не ушёл: нет разрешения «Локальная сеть» или сеть недоступна.
    package static var wakeNotSent: String { L("Пакет не отправлен — нет доступа к «Локальной сети»") }
    /// Вторая строка тоста: где включить (в одну строку с заголовком не помещается).
    package static var wakeNotSentWhere: String { L("Системные настройки → Конфиденциальность и безопасность → Локальная сеть → Mac Utils") }

    package static func didNotWake(_ name: String) -> String {
        L("«%@» не проснулся — проверьте, что Mac в той же сети, что ПК, и что Wake-on-LAN включён в BIOS и в сетевой карте ПК", name)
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
