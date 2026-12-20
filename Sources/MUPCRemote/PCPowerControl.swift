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
        /// ПК принял команду, но через минуту всё ещё на связи: программа не даёт закрыть сеанс.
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

    package init(action: PCPowerAction, force: Bool, phase: Phase, sentAt: Date, changedAt: Date) {
        self.action = action; self.force = force; self.phase = phase; self.sentAt = sentAt; self.changedAt = changedAt
    }
}

/// Событие для тоста Mac Utils (меню могло быть закрыто).
package enum PCPowerEvent: Equatable, Sendable {
    case back(after: TimeInterval)
    case notBack
    case stuck(PCPowerAction)
}

/// Машина состояний одной строки ПК: команда → ответ ПК → связь пропала / вернулась → время. Чистая: время — снаружи.
package struct PCPowerTracker: Equatable, Sendable {
    /// Принял, но через столько всё ещё на связи — «не выключился».
    package static let stuckAfter: TimeInterval = 60
    /// Перезагрузка: столько ждём ПК обратно.
    package static let restartWait: TimeInterval = 300
    /// «Перезагружен за 1 мин 12 с» — столько видно в строке.
    package static let backShown: TimeInterval = 600
    /// Отказ — столько видно в строке.
    package static let failedShown: TimeInterval = 120

    package private(set) var state: PCPowerState?

    package init(state: PCPowerState? = nil) { self.state = state }

    /// Команда отправлена (в том числе «принудительно» после «не выключился»).
    package mutating func send(_ action: PCPowerAction, force: Bool, now: Date) {
        state = PCPowerState(action: action, force: force, phase: .sending, sentAt: now, changedAt: now)
    }

    /// Ответ ПК на последнюю команду.
    package mutating func reply(_ reply: PCPowerReply, now: Date) {
        guard var s = state, s.phase == .sending else { return }
        s.phase = reply == .done ? .accepted : .failed(reply)
        s.changedAt = now
        state = s
    }

    /// Связь MU Link с ПК появилась или пропала.
    package mutating func link(online: Bool, now: Date) -> PCPowerEvent? {
        guard var s = state else { return nil }
        if online {
            switch s.phase {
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
        case .accepted, .stuck:
            switch s.action {
            case .restart: s.phase = .goingDown
            case .shutdown: s.phase = .off
            case .sleep: s.phase = .asleep
            }
            s.changedAt = now; state = s
        case .back:
            // Перезагрузился и снова пропал — это уже не наша команда.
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
        case .back where age >= Self.backShown, .failed where age >= Self.failedShown:
            state = nil
        default: break
        }
        return nil
    }

    /// «Оставить» у «не выключился», закрыть отказ.
    package mutating func dismiss() { state = nil }

    /// Когда снова позвать `tick` (nil — ждать нечего).
    package var nextDeadline: Date? {
        guard let s = state else { return nil }
        switch s.phase {
        case .accepted: return s.changedAt.addingTimeInterval(Self.stuckAfter)
        case .goingDown: return s.changedAt.addingTimeInterval(Self.restartWait)
        case .back: return s.changedAt.addingTimeInterval(Self.backShown)
        case .failed: return s.changedAt.addingTimeInterval(Self.failedShown)
        default: return nil
        }
    }

    /// ПК пропал по нашей команде: без «пропал — похоже, нет света», «вероятно, выключился» и «вернулся» от Moonlight.
    package var expectsOffline: Bool {
        switch state?.phase {
        case .accepted?, .goingDown?, .off?, .asleep?, .notBack?, .back?, .stuck?: return true
        default: return false
        }
    }

    /// Что переживает перезапуск Mac Utils: «выключен с этого Mac» и «спит».
    package var persistent: PCPowerState? {
        switch state?.phase {
        case .off?, .asleep?: return state
        default: return nil
        }
    }
}
