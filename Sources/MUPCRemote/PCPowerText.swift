import Foundation

/// Строки «Питания ПК» (макет pc-power-1220): пункты меню ⏻, подтверждение в строке ПК, состояние после команды, тосты.
package enum PCPowerText {
    // MARK: меню ⏻

    package static func menuTitle(_ action: PCPowerAction) -> String {
        switch action {
        case .restart: return L("Перезагрузить…")
        case .shutdown: return L("Выключить…")
        case .sleep: return L("Сон")
        }
    }

    package static var lockTitle: String { L("Заблокировать") }
    package static var menuLabel: String { L("Питание ПК") }

    /// Под серыми пунктами у ПК со старым приложением.
    package static func needsUpdate(_ app: String?) -> String {
        L("Обновите %@ на ПК — эта версия не умеет выключать ПК с Mac", app ?? L("приложение"))
    }

    // MARK: подтверждение

    /// Сон и «Заблокировать» — без подтверждения: ничего не теряется.
    package static func needsConfirmation(_ action: PCPowerAction) -> Bool { action != .sleep }

    package static func confirmTitle(_ action: PCPowerAction, force: Bool, name: String) -> String {
        switch (action, force) {
        case (.restart, false): return L("Перезагрузить «%@»?", name)
        case (.restart, true): return L("Перезагрузить принудительно?")
        case (.shutdown, true): return L("Выключить принудительно?")
        default: return L("Выключить «%@»?", name)
        }
    }

    package static func confirmButton(_ action: PCPowerAction, force: Bool) -> String {
        switch (action, force) {
        case (.restart, false): return L("Перезагрузить")
        case (.restart, true): return L("Перезагрузить принудительно")
        case (.shutdown, true): return L("Выключить принудительно")
        default: return L("Выключить")
        }
    }

    package static var cancel: String { L("Отмена") }

    /// Строка подтверждения: значок и текст; `warns` — жёлтым.
    package struct Line: Equatable, Sendable {
        package var symbol: String
        package var text: String
        package var warns: Bool
    }

    /// Последствия — только те, что правда есть (из `status` ПК).
    /// `wakeShown` — кнопка «Разбудить» видна (включена в Параметрах): без неё не обещаем её, а говорим, где включить.
    package static func consequences(_ action: PCPowerAction, force: Bool, pc: PCRemoteInfo, wakeShown: Bool = true) -> [Line] {
        var out: [Line] = []
        if let s = pc.session, s.kind == .rdp, s.fromThisMac, s.state == .active || s.state == .locked {
            out.append(Line(symbol: "display", text: L("RDP-сеанс с этого Mac оборвётся"), warns: false))
        }
        if let s = pc.session, s.kind == .console, s.state == .active, let idle = s.idleSec, idle < 600 {
            out.append(Line(symbol: "person", text: L("На ПК кто-то работает: ввод %@ назад", idleText(idle)), warns: false))
        }
        if force {
            out.append(Line(symbol: "doc", text: L("Программы закроются без сохранения — несохранённое пропадёт"), warns: true))
        } else {
            out.append(Line(symbol: "doc", text: L("Программы с несохранёнными изменениями попросят сохранить — на самом ПК"), warns: false))
        }
        if action == .shutdown {
            switch pc.wake {
            case .ready?, .waking?:
                out.append(Line(symbol: "wifi", text: wakeShown ? L("Включить снова: «Разбудить» из этой сети")
                    : L("Включить снова: сначала включите «Показывать «Разбудить»» в Параметрах"), warns: false))
            case .otherNetwork?: out.append(Line(symbol: "exclamationmark.triangle", text: L("Включить отсюда не выйдет — Mac не в сети ПК"), warns: true))
            case .noAddress?, nil: out.append(Line(symbol: "exclamationmark.triangle", text: L("Включить отсюда не выйдет — ПК не сообщил MAC-адрес"), warns: true))
            }
        }
        return out
    }

    static func idleText(_ seconds: Int) -> String {
        seconds < 60 ? L("меньше минуты") : L("%lld мин", seconds / 60)
    }

    // MARK: строка ПК после команды

    /// Метка справа от имени: «перезагружается…», «выключен», «не выключился».
    package static func pill(_ s: PCPowerState) -> String? {
        switch s.phase {
        case .sending, .accepted, .goingDown:
            switch s.action {
            case .restart: return L("перезагружается…")
            case .shutdown: return L("выключается…")
            case .sleep: return L("засыпает…")
            }
        case .stuck:
            switch s.action {
            case .restart: return L("не перезагрузился")
            case .shutdown: return L("не выключился")
            case .sleep: return L("не заснул")
            }
        case .off: return L("выключен")
        case .asleep: return L("спит")
        case .notBack: return L("не в сети")
        case .unsure: return L("нет ответа")
        case .back, .failed: return nil
        }
    }

    /// Жёлтым: ждём, не вышло, не вернулся.
    package static func warns(_ s: PCPowerState) -> Bool {
        switch s.phase {
        case .stuck, .notBack, .failed: return true
        default: return false
        }
    }

    /// Строка состояния под именем ПК.
    package static func line(_ s: PCPowerState, appName: String?, calendar: Calendar = .current) -> String {
        let sent = time(s.sentAt, calendar: calendar)
        switch s.phase {
        case .sending: return L("Команда отправлена — ждём ответ ПК")
        case .unsure: return L("ПК не ответил — ждём до 2 мин, пропадёт ли он со связи")
        case .accepted:
            switch s.action {
            case .restart: return L("Перезагружается… · команда в %@", sent)
            case .shutdown: return L("Выключается… · команда в %@", sent)
            case .sleep: return L("Засыпает… · команда в %@", sent)
            }
        case .goingDown: return L("Перезагружается… · ждём ПК до 5 мин")
        case .back(let after): return L("Перезагружен за %@", duration(after))
        case .notBack: return L("Не вернулся после перезагрузки (5 мин)")
        case .off: return L("Выключен с этого Mac в %@", time(s.changedAt, calendar: calendar))
        case .asleep: return L("Спит с %@", time(s.changedAt, calendar: calendar))
        case .stuck:
            switch s.action {
            case .restart: return L("Не перезагрузился: программа на ПК не даёт закрыть сеанс — наверное, просит сохранить изменения")
            case .shutdown: return L("Не выключился: программа на ПК не даёт закрыть сеанс — наверное, просит сохранить изменения")
            case .sleep: return L("Не заснул за минуту")
            }
        case .failed(let reply): return failure(reply, action: s.action, appName: appName)
        }
    }

    /// Почему не вышло.
    package static func failure(_ reply: PCPowerReply, action: PCPowerAction, appName: String?) -> String {
        let app = appName ?? "MU Station"
        switch reply {
        case .done: return ""
        case .disabled: return L("Не выполнено: на ПК выключено «Питание с Mac» (%@ → Функции)", app)
        case .busy: return L("Прошлая команда ещё выполняется — повторить можно через 2 мин или принудительно")
        case .unsupported: return needsUpdate(appName)
        case .noAnswer: return L("ПК не ответил и остался на связи — команда, похоже, не выполнена")
        case .notConnected: return L("Нет связи с ПК — команда не отправлена")
        case .windows(5?): return L("Windows не дала: нет прав (код 5)")
        case .windows(2?) where action == .sleep: return L("Сон на этом ПК недоступен (код 2)")
        case .windows(1115?), .windows(1190?): return L("Windows уже выключается — закончите на самом ПК")
        case .windows(let code?): return L("Windows не выполнила команду (код %lld)", code)
        case .windows(nil): return L("ПК не ответил и остался на связи — команда, похоже, не выполнена")
        case .other(let why): return L("ПК не выполнил команду (%@)", why)
        }
    }

    /// Под строкой ПК — «…принудительно» и «Оставить»: «не выключился» и «прошлая команда ещё выполняется».
    /// У сна «принудительно» нет — только «Оставить».
    package static func offersForce(_ s: PCPowerState) -> Bool {
        guard s.action != .sleep else { return false }
        switch s.phase {
        case .stuck, .failed(.busy): return true
        default: return false
        }
    }

    package static func offersKeep(_ s: PCPowerState) -> Bool {
        if case .stuck = s.phase { return true }
        return offersForce(s)
    }

    /// Кнопки у «не выключился»: «Выключить принудительно…» и «Оставить».
    package static func forceButton(_ action: PCPowerAction) -> String {
        action == .restart ? L("Перезагрузить принудительно…") : L("Выключить принудительно…")
    }

    package static var keep: String { L("Оставить") }

    // MARK: тосты

    package static func backToast(_ name: String) -> String { L("«%@» снова в сети", name) }
    package static func backDetail(_ after: TimeInterval) -> String { L("Перезагружен за %@ · можно подключаться", duration(after)) }
    package static func notBackToast(_ name: String) -> String { L("«%@» не вернулся после перезагрузки", name) }
    package static func stuckToast(_ name: String, _ action: PCPowerAction) -> String {
        action == .restart ? L("«%@» не перезагрузился — программа на ПК не даёт закрыть сеанс", name)
            : action == .sleep ? L("«%@» не заснул", name)
            : L("«%@» не выключился — программа на ПК не даёт закрыть сеанс", name)
    }
    package static func lockedToast(_ name: String) -> String { L("«%@» заблокирован", name) }

    // MARK: формат

    /// «1 мин 12 с», «48 с», «7 мин».
    package static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return L("%lld с", total) }
        let m = total / 60, s = total % 60
        if m >= 10 || s == 0 { return L("%lld мин", m) }
        return L("%lld мин %lld с", m, s)
    }

    static func time(_ date: Date, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}
