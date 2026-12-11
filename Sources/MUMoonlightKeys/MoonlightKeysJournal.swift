import Foundation

// Строки журнала и самопроверки клавиш Moonlight (`Log.moonlight`, ключи запуска): по-русски, не интерфейс — на экран
// Mac Utils не попадают, поэтому не переводятся.

extension KeyStroke {
    /// Только коды: «вниз 8 ⌘» / «модификатор 55 —» / «вниз 12 ⌘ (повтор)».
    package var description: String {
        let name: String
        switch kind {
        case .down: name = "вниз"
        case .up: name = "вверх"
        case .flags: name = "модификатор"
        }
        return "\(name) \(keyCode) \(KeyStroke.modifierText(flags))\(isRepeat ? " (повтор)" : "")"
    }
}

extension MoonlightKeysService {
    /// Строка журнала на нажатие ⌥Tab (с ⇧ — тоже), пока впереди Moonlight; nil — не ⌥Tab или его отпускание.
    package nonisolated static func altTabLine(_ stroke: KeyStroke, _ action: MoonlightKeyAction) -> String? {
        let mods = KeyMods(flags: stroke.flags).subtracting(.shift)
        guard stroke.kind == .down, stroke.keyCode == KeyCode.tab, mods == .option else { return nil }
        let name = KeyFlags.has(stroke.flags, KeyFlags.shift) ? "⇧⌥Tab" : "⌥Tab"
        switch action {
        case let .replace(list) where list.contains { $0.kind == .down && $0.keyCode == KeyCode.tab }:
            return "\(name): шаг отправлен тапом"
        case .replace:
            return "\(name): автоповтор поглощён"
        default:
            return "\(name): пропущен (правило выкл)"
        }
    }

    /// Строка журнала о запуске перехватов: основной и второй (сеанс — горячие клавиши Mac Utils и ⌘Tab из Logi).
    package static func startLine(main: Bool, session: Bool?) -> String {
        let sessionText = session.map { $0 ? "второй (сеанс, горячие клавиши и ⌘Tab) запущен" : "второй (сеанс) НЕ запущен" } ?? "второго нет"
        return "перехват \(main ? "запущен" : "НЕ запущен"), \(sessionText)"
    }

    /// Итоговая комбинация для журнала: перехват, Ctrl, свои события, ⌘, скриншот.
    package static func summary(_ options: MoonlightProbeOptions) -> String {
        "перехват \(options.level.rawValue), Ctrl \(options.control.rawValue), свои события \(options.route.rawValue), ⌘ \(options.commandMode.rawValue), скриншот \(options.shot.rawValue)"
    }
}

extension MoonlightWindowMode {
    /// Для журнала и прототипа.
    package var title: String {
        switch self {
        case .none: return "окна нет"
        case .windowed: return "в окне"
        case .fullScreen: return "на весь экран"
        }
    }

    /// Для журнала: сколько окон у pid и их слои (без заголовков).
    package static func summary(_ windows: [Window]) -> String {
        windows.isEmpty ? "окон 0" : "окон \(windows.count), слои \(windows.map { String($0.layer) }.joined(separator: ","))"
    }
}

extension MoonlightFront {
    /// Для журнала, детектора и прототипа.
    package var title: String {
        switch self {
        case let .front(pid): return "впереди (pid \(pid))"
        case .runningNotFront: return "запущен, не впереди"
        case .notRunning: return "не запущен"
        }
    }
}

extension MoonlightPostRoute {
    /// Для журнала и подсказок прототипа.
    package var title: String {
        switch self {
        case .pid: return "в процесс Moonlight"
        case .hid: return "как с клавиатуры (HID)"
        case .session: return "на уровне сеанса"
        }
    }
}

extension MoonlightKeysTap {
    /// Почему macOS отключила перехват — для строки журнала.
    nonisolated static func disabledReason(byUserInput: Bool) -> String {
        byUserInput ? "пользователем или системой" : "по тайм-ауту (главный поток занят)"
    }
}

extension MoonlightKeysLag {
    /// Строка журнала о заметных опозданиях за окно `window`.
    static func line(slow: Int, worst: TimeInterval) -> String {
        "\(slow) нажатий/отпусканий дошли до перехвата с опозданием ≥ \(Int(threshold * 1000)) мс, наибольшее \(Int(worst * 1000)) мс — главный поток Mac Utils был занят"
    }
}
