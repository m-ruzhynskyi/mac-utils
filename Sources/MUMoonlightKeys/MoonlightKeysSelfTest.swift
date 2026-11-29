import AppKit
import MUCore

/// Самопроверка без Moonlight: таблица «вход → выход» через ту же машину, без отправки в систему.
package enum MoonlightKeysSelfTest {
    package static let flag = "--moonlight-keys-selftest"

    /// Нажатие сочетания (модификаторы отдельными событиями, клавиша, отпускания) → что уходит в Moonlight.
    package static func strokes(_ keyCode: Int64, _ mods: KeyMods, machine: inout MoonlightKeysMachine) -> [KeyStroke] {
        var input: [KeyStroke] = []
        var held: UInt64 = 0
        let modifierKeys: [(KeyMods, Int64)] = [(.command, MoonlightKeys.keyLeftCommand), (.control, 59), (.option, 58), (.shift, 56)]
        for (mod, code) in modifierKeys where mods.contains(mod) {
            held |= mod.flags
            input.append(KeyStroke(.flags, code, held))
        }
        if keyCode >= 0 {
            input.append(KeyStroke(.down, keyCode, held))
            input.append(KeyStroke(.up, keyCode, held))
        }
        for (mod, code) in modifierKeys.reversed() where mods.contains(mod) {
            held &= ~mod.flags
            input.append(KeyStroke(.flags, code, held))
        }
        var output: [KeyStroke] = []
        for stroke in input {
            switch machine.process(stroke, front: true, synthetic: false) {
            case .pass: output.append(stroke)
            case let .modify(out): output.append(out)
            case let .replace(list): output += list
            case .hotKey: break
            }
        }
        return output
    }

    private static func machine(control: MoonlightKeysMachine.ControlMode, reserved: [MoonlightReservedKey]) -> MoonlightKeysMachine {
        var machine = MoonlightKeysMachine(enabled: Set(MoonlightShortcut.all.map(\.id)))
        machine.controlMode = control
        machine.reserved = reserved
        return machine
    }

    /// Случаи: вся таблица (включая выключенные по умолчанию), ⌘ отдельно, ⌘ + клавиша вне таблицы, ⌘Tab, свои горячие клавиши.
    private static func cases(reserved: [MoonlightReservedKey]) -> [(title: String, key: Int64, mods: KeyMods, shortcut: MoonlightShortcut?)] {
        MoonlightShortcut.all.map { ($0.title, $0.keyCode, $0.mods, $0) }
            + [("⌘ отдельно → Win", -1, .command, nil), ("⌘E вне таблицы → Win+E", 14, .command, nil), ("⌘Tab остаётся на Mac", KeyCode.tab, .command, nil)]
            + reserved.map { ("горячая клавиша Mac Utils \($0.id)", $0.keyCode, $0.mods, nil) }
    }

    /// Строки «вход → выход» для режима Ctrl.
    package static func lines(reserved: [MoonlightReservedKey], control: MoonlightKeysMachine.ControlMode = .press) -> [String] {
        cases(reserved: reserved).map { item in
            var machine = machine(control: control, reserved: reserved)
            let out = strokes(item.key, item.mods, machine: &machine)
            return "клавиши Moonlight, самопроверка (Ctrl \(control.rawValue)): \(item.title): \(out.isEmpty ? "ничего" : out.map(\.description).joined(separator: ", "))"
        }
    }

    /// Что не так: по каждому случаю ожидаемый результат. Пусто — всё верно.
    package static func failures(reserved: [MoonlightReservedKey]) -> [String] {
        var problems: [String] = []
        for control in [MoonlightKeysMachine.ControlMode.press, .flags] {
            for item in cases(reserved: reserved) {
                var machine = machine(control: control, reserved: reserved)
                let out = strokes(item.key, item.mods, machine: &machine)
                let tag = "Ctrl \(control.rawValue), \(item.title)"
                if let shortcut = item.shortcut {
                    switch shortcut.output {
                    case .combo:
                        guard let expected = shortcut.translated(KeyStroke(.down, item.key, item.mods.flags)) else { continue }
                        if !out.contains(expected) { problems.append("\(tag): нет \(expected)") }
                        if out.contains(where: { KeyFlags.has($0.flags, KeyFlags.command) }) { problems.append("\(tag): ушла ⌘ (Win)") }
                        if control == .press, KeyFlags.has(expected.flags, KeyFlags.control),
                           !out.contains(where: { $0.kind == .flags && $0.keyCode == KeyCode.leftControl && KeyFlags.has($0.flags, KeyFlags.control) }) {
                            problems.append("\(tag): Ctrl не нажат отдельным событием")
                        }
                    case let .strokes(list):
                        if !(out.count >= list.count && out.indices.contains { start in Array(out.dropFirst(start).prefix(list.count)) == list }) {
                            problems.append("\(tag): нет последовательности")
                        }
                    case .block:
                        if !out.isEmpty { problems.append("\(tag): что-то ушло") }
                    }
                } else if item.key < 0 {
                    if out.map(\.kind) != [.flags, .flags] { problems.append("\(tag): ⌘ отдельно — не Win") }
                } else if item.key == KeyCode.tab || item.title.hasPrefix("горячая") {
                    if out.contains(where: { $0.kind == .flags && $0.keyCode == MoonlightKeys.keyLeftCommand }) {
                        problems.append("\(tag): на ПК нажата Win")
                    }
                    if !out.contains(KeyStroke(.down, item.key, item.mods.flags)) { problems.append("\(tag): клавиша не дошла как есть") }
                } else if out.first != KeyStroke(.flags, MoonlightKeys.keyLeftCommand, KeyMods.command.flags) {
                    problems.append("\(tag): ⌘ вне таблицы — не Win+клавиша")
                }
            }
        }
        return problems
    }
}

/// Ключи для проверки без Moonlight (менеджер запускает бинарник тестовой сборки рядом с работающим Mac Utils).
/// Выходят ДО запуска приложения: без перехвата, горячих клавиш, меню, диалогов и звука, настройки не пишут.
package enum MoonlightKeysCLI {
    package static let detectFlag = "--moonlight-keys-detect"
    package static let targetFlag = "--moonlight-keys-target"

    package struct Request: Equatable, Sendable {
        package var selfTest = false
        package var detectSeconds: Double?
        package var target: String?
    }

    /// nil — ни самопроверки, ни детектора: обычный запуск.
    package static func parse(_ arguments: [String]) -> Request? {
        var request = Request()
        request.selfTest = arguments.contains(MoonlightKeysSelfTest.flag)
        for argument in arguments {
            let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            if parts[0] == detectFlag, let seconds = Double(parts[1]), seconds > 0 { request.detectSeconds = min(seconds, 600) }
            if parts[0] == targetFlag, !parts[1].isEmpty { request.target = parts[1] }
        }
        return request.selfTest || request.detectSeconds != nil ? request : nil
    }

    /// Строка детектора: передняя программа, решение, режим окна.
    package static func detectLine(front: (bundle: String?, pid: pid_t?), state: MoonlightFront, window: String) -> String {
        "детектор: впереди \(front.bundle ?? "—") pid \(front.pid.map(String.init) ?? "—") → Moonlight \(state.title); окно \(window)"
    }

    /// Код выхода, если ключ был; nil — запускать приложение как обычно.
    @MainActor
    package static func run(arguments: [String], reserved: () -> [MoonlightReservedKey], output: (String) -> Void) -> Int32? {
        guard let request = parse(arguments) else { return nil }
        let detector = MoonlightFrontDetector.shared
        if let target = request.target { detector.target = target }
        var code: Int32 = 0
        if request.selfTest {
            let keys = reserved()
            for control in [MoonlightKeysMachine.ControlMode.press, .flags] {
                MoonlightKeysSelfTest.lines(reserved: keys, control: control).forEach(output)
            }
            let problems = MoonlightKeysSelfTest.failures(reserved: keys)
            problems.forEach { output("самопроверка: ОШИБКА \($0)") }
            output(problems.isEmpty ? "самопроверка: всё верно (\(MoonlightShortcut.all.count) замен, оба режима Ctrl)" : "самопроверка: ошибок \(problems.count)")
            if !problems.isEmpty { code = 1 }
        }
        if let seconds = request.detectSeconds {
            output("детектор: цель \(detector.target), \(Int(seconds)) с, раз в 0,5 с (только чтение)")
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                detector.refresh()
                let state = detector.state
                let window: String
                if let pid = state.pid ?? NSRunningApplication.runningApplications(withBundleIdentifier: detector.target).first?.processIdentifier {
                    let info = MoonlightSystem.windowInfo(pid: pid, frontmost: state.pid != nil)
                    window = "\(info.mode.title) (\(info.summary))"
                } else {
                    window = "—"
                }
                output(detectLine(front: detector.front, state: state, window: window))
            }
        }
        return code
    }
}
