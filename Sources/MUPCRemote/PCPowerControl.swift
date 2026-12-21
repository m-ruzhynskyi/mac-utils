import Foundation

/// Перезагрузка, выключение и сон ПК по команде человека с Mac (MU Link §6.8). Модуль от MU Link не зависит: команды
/// шлёт приложение, ответ ПК приходит сюда как `PCPowerReply`. Здесь — что показывает строка ПК после команды.
package enum PCPowerAction: String, Codable, Equatable, Sendable, CaseIterable {
    case restart, shutdown, sleep
}

/// Ответ ПК на команду питания (приложение переводит его из `ack` MU Link).
package enum PCPowerReply: Codable, Equatable, Sendable {
    case done
    /// На ПК выключено «Питание с Mac» (`ack` `disabled`).
    case disabled
    /// Выключение уже идёт (`ack` `busy`).
    case busy
    /// ПК без `"power-ctl"` — старое приложение на ПК.
    case unsupported
    /// ПК не ответил вовремя.
    case noAnswer
    /// Связь оборвалась до ответа: выполнил ли ПК команду — неизвестно.
    case notConnected
    /// shutdown.exe вернул ошибку (`win-<код>`); nil — код неизвестен.
    case windows(code: Int?)
    case other(String)

    /// `ack` `error` → ответ: `disabled`, `busy`, `unsupported`, `win-5`…
    package static func from(error: String) -> PCPowerReply {
        switch error {
        case "disabled": return .disabled
        case "busy": return .busy
        case "unsupported": return .unsupported
        default:
            if error.hasPrefix("win-") { return .windows(code: Int(error.dropFirst(4))) }
            return .other(error)
        }
    }
}

/// Умеет ли ПК на связи команды питания.
package enum PCPowerSupport: Equatable, Sendable {
    case supported
    /// ПК на связи, но приложение на нём старое: пункты серые, «Обновите … на ПК».
    case needsUpdate
}

/// Состояние строки ПК после команды питания.
package struct PCPowerState: Codable, Equatable, Sendable {
    package enum Phase: Codable, Equatable, Sendable {
        /// Команда ушла, ждём `ack`.
        case sending
        /// ПК принял команду, связь ещё есть.
        case accepted
        /// Ответа нет (не пришёл за 6 с, связь оборвалась до него, shutdown.exe на ПК не вышел вовремя): команда могла
        /// сработать. Пропадёт ПК за `unsureWait` — сработала; останется на связи — нет.
        case unsure(PCPowerReply)
        /// Перезагрузка: связь пропала, ждём ПК обратно.
        case goingDown
        /// Перезагрузка прошла: ПК снова на связи через `after` секунд после команды.
        case back(after: TimeInterval)
        /// Перезагрузка: ПК не вернулся за 5 мин.
        case notBack
        /// Выключен с этого Mac.
        case off
        /// Спит после команды с этого Mac.
        case asleep
        /// ПК принял команду, но через минуту всё ещё на связи: программа не даёт закрыть сеанс (или сон не вышел).
        case stuck
        /// Не вышло — причина в ответе.
        case failed(PCPowerReply)
    }

    package var action: PCPowerAction
    package var force: Bool
    package var phase: Phase
    /// Когда отправлена команда.
    package var sentAt: Date
    /// Когда сменилась фаза.
    package var changedAt: Date
    /// Связь пропала, пока ждали `ack` (nil — нет).
    package var droppedAt: Date?

    /// Команда ещё идёт: пункты ⏻ серые — вторая команда молча заменила бы первую.
    package var inFlight: Bool {
        switch phase {
        case .sending, .accepted, .unsure, .goingDown: return true
        default: return false
        }
    }

    package init(action: PCPowerAction, force: Bool, phase: Phase, sentAt: Date, changedAt: Date, droppedAt: Date? = nil) {
        self.action = action; self.force = force; self.phase = phase; self.sentAt = sentAt; self.changedAt = changedAt
        self.droppedAt = droppedAt
    }
}

/// Событие для тоста Mac Utils (меню могло быть закрыто).
package enum PCPowerEvent: Equatable, Sendable {
    case back(after: TimeInterval)
    case notBack
    case stuck(PCPowerAction)
}

/// Машина состояний одной строки ПК: команда → ответ ПК → связь пропала / вернулась → время. Чистая: время — снаружи.
///
/// Тревоги «пропал — похоже, нет света» (Moonlight) и «вероятно, выключился» (ДБЖ) молчат (`quiet`) только для этого ПК и
/// только недолго: пока ждём ответ и обрыв после него, и `quietAfterDrop` после обрыва. «Не выключился», отказ, «не
/// вернулся» и ПК снова на связи — тревоги сразу как обычно.
package struct PCPowerTracker: Equatable, Sendable {
    /// Принял, но через столько всё ещё на связи — «не выключился».
    package static let stuckAfter: TimeInterval = 60
    /// «Не выключился» видно столько; обрыв за это время — человек у ПК всё же выключил (наша команда).
    package static let stuckShown: TimeInterval = 300
    /// Ответа нет: обрыв за столько — команда сработала; ПК остался на связи — не сработала.
    package static let unsureWait: TimeInterval = 120
    /// Пока ждём `ack` (6 с у MU Link) — не дольше столько.
    package static let sendingQuiet: TimeInterval = 30
    /// После обрыва по нашей команде тревоги молчат столько: Moonlight говорит «пропал» через 60 с тишины и проверку.
    package static let quietAfterDrop: TimeInterval = 180
    /// Перезагрузка: столько ждём ПК обратно (и молчим).
    package static let restartWait: TimeInterval = 300
    /// ПК вернулся — столько не повторяем «вернулся» от Moonlight (свой тост «снова в сети» уже был). «Пропал» — сразу.
    package static let returnQuiet: TimeInterval = 120
    /// «Перезагружен за 1 мин 12 с» — столько видно в строке.
    package static let backShown: TimeInterval = 600
    /// Отказ — столько видно в строке.
    package static let failedShown: TimeInterval = 120
    /// «Не вернулся после перезагрузки» — столько видно в строке.
    package static let notBackShown: TimeInterval = 1800
    /// «Выключен с этого Mac в 21:42», «Спит с 21:45» — столько (и после перезапуска Mac Utils), дальше время без даты врёт.
    package static let keptShown: TimeInterval = 12 * 3600

    package private(set) var state: PCPowerState?

    package init(state: PCPowerState? = nil) { self.state = state }

    /// Команда отправлена (в том числе «принудительно» после «не выключился»).
    package mutating func send(_ action: PCPowerAction, force: Bool, now: Date) {
        state = PCPowerState(action: action, force: force, phase: .sending, sentAt: now, changedAt: now)
    }

    /// Команда не ушла (ПК не на связи): сразу отказ, без ожидания обрыва.
    package mutating func reject(_ action: PCPowerAction, force: Bool, reply: PCPowerReply, now: Date) {
        state = PCPowerState(action: action, force: force, phase: .failed(reply), sentAt: now, changedAt: now)
    }

    /// Ответ, после которого неизвестно, выполнил ли ПК команду.
    package static func isUnsure(_ reply: PCPowerReply) -> Bool {
        switch reply {
        case .noAnswer, .notConnected, .windows(code: nil): return true
        default: return false
        }
    }

    /// Ответ ПК на последнюю команду.
    package mutating func reply(_ reply: PCPowerReply, now: Date) {
        guard var s = state, s.phase == .sending else { return }
        if reply == .done || Self.isUnsure(reply), let dropped = s.droppedAt {
            // Связь пропала раньше ответа — команда сработала.
            state = Self.down(s, at: dropped); return
        }
        s.phase = reply == .done ? .accepted : Self.isUnsure(reply) ? .unsure(reply) : .failed(reply)
        s.changedAt = now
        state = s
    }

    private static func down(_ s: PCPowerState, at: Date) -> PCPowerState {
        var s = s
        switch s.action {
        case .restart: s.phase = .goingDown
        case .shutdown: s.phase = .off
        case .sleep: s.phase = .asleep
        }
        s.changedAt = at; s.droppedAt = nil
        return s
    }

    /// Связь MU Link с ПК появилась или пропала.
    package mutating func link(online: Bool, now: Date) -> PCPowerEvent? {
        guard var s = state else { return nil }
        let age = now.timeIntervalSince(s.changedAt)
        if online {
            switch s.phase {
            case .sending:
                s.droppedAt = nil; state = s
            case .goingDown, .notBack:
                // Не вернулся за 5 мин, но потом всё же вернулся — тоже перезагрузился (дольше обычного).
                s.phase = .back(after: now.timeIntervalSince(s.sentAt)); s.changedAt = now; state = s
                return .back(after: now.timeIntervalSince(s.sentAt))
            case .off, .asleep:
                // ПК снова на связи (разбудили, включили) — «выключен с этого Mac» больше не правда.
                state = nil
            default: break
            }
            return nil
        }
        switch s.phase {
        case .sending:
            if s.droppedAt == nil { s.droppedAt = now; state = s }
        case .accepted:
            state = Self.down(s, at: now)
        case .stuck where s.action == .sleep:
            // «Не заснул» — сон не вышел (запрещён, Modern Standby): пропал позже — не наш сон, тревоги как обычно.
            state = nil
        case .unsure where age <= Self.unsureWait, .stuck where age <= Self.stuckShown:
            // Без ответа — команда сработала; «не выключился» — человек у ПК всё же выключил.
            state = Self.down(s, at: now)
        case .unsure, .stuck, .back:
            // Пропал позже или уже вернулся после перезагрузки — это не наша команда.
            state = nil
        default: break
        }
        return nil
    }

    /// Ход времени: «не выключился» через минуту, «не вернулся» через 5 мин; итоги и отказы гаснут сами.
    package mutating func tick(now: Date) -> PCPowerEvent? {
        guard var s = state else { return nil }
        let age = now.timeIntervalSince(s.changedAt)
        switch s.phase {
        case .accepted where age >= Self.stuckAfter:
            s.phase = .stuck; s.changedAt = now; state = s
            return .stuck(s.action)
        case .goingDown where age >= Self.restartWait:
            s.phase = .notBack; s.changedAt = now; state = s
            return .notBack
        case .unsure where age >= Self.unsureWait:
            // ПК так и не пропал — команда не сработала.
            s.phase = .failed(.noAnswer); s.changedAt = now; state = s
        case .sending where age >= Self.sendingQuiet:
            // Ответ так и не пришёл (не должно быть: у MU Link свой тайм-аут) — как «нет ответа».
            s.phase = .unsure(.noAnswer); s.changedAt = now; state = s
        case .back where age >= Self.backShown, .failed where age >= Self.failedShown, .stuck where age >= Self.stuckShown,
             .notBack where age >= Self.notBackShown, .off where age >= Self.keptShown, .asleep where age >= Self.keptShown:
            state = nil
        default: break
        }
        return nil
    }

    /// «Оставить» у «не выключился» / «не заснул», закрыть отказ.
    package mutating func dismiss() { state = nil }

    /// Когда снова позвать `tick` (nil — ждать нечего).
    package var nextDeadline: Date? {
        guard let s = state else { return nil }
        let wait: TimeInterval
        switch s.phase {
        case .sending: wait = Self.sendingQuiet
        case .accepted: wait = Self.stuckAfter
        case .unsure: wait = Self.unsureWait
        case .goingDown: wait = Self.restartWait
        case .back: wait = Self.backShown
        case .failed: wait = Self.failedShown
        case .stuck: wait = Self.stuckShown
        case .notBack: wait = Self.notBackShown
        case .off, .asleep: wait = Self.keptShown
        }
        return s.changedAt.addingTimeInterval(wait)
    }

    /// Молчат ли «пропал — похоже, нет света», «вероятно, выключился» и прочие тосты Moonlight об этом ПК: только пока он
    /// пропадает по нашей команде и недолго после. Отказ, «не выключился», «не вернулся», ПК снова на связи — нет.
    package func quiet(now: Date) -> Bool {
        guard let s = state else { return false }
        let age = now.timeIntervalSince(s.changedAt)
        switch s.phase {
        case .sending: return now.timeIntervalSince(s.sentAt) < Self.sendingQuiet
        case .accepted: return age < Self.stuckAfter
        case .unsure: return age < Self.unsureWait
        case .goingDown: return age < Self.restartWait
        case .off, .asleep: return age < Self.quietAfterDrop
        case .back, .notBack, .stuck, .failed: return false
        }
    }

    /// Только «вернулся» от Moonlight: ПК только что вернулся после нашей перезагрузки, свой тост уже был.
    package func quietReturn(now: Date) -> Bool {
        if quiet(now: now) { return true }
        guard let s = state, case .back = s.phase else { return false }
        return now.timeIntervalSince(s.changedAt) < Self.returnQuiet
    }


    /// Что переживает перезапуск Mac Utils: «выключен с этого Mac» и «спит» (не дольше `keptShown`, тревоги — по `quiet`).
    package var persistent: PCPowerState? {
        switch state?.phase {
        case .off?, .asleep?: return state
        default: return nil
        }
    }
}
