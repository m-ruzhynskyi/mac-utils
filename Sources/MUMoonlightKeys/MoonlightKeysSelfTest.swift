import AppKit
import MUCore

/// Самопроверка без Moonlight: таблица «вход → выход» через ту же машину, без отправки в систему.
package enum MoonlightKeysSelfTest {
    package static let flag = "--moonlight-keys-selftest"

    /// Нажатие сочетания (модификаторы отдельными событиями, клавиша, отпускания) → что уходит в Moonlight.
    package static func strokes(_ keyCode: Int64, _ mods: KeyMods, machine: inout MoonlightKeysMachine) -> [KeyStroke] {
        var actions: [MoonlightKeyAction] = []
        return strokes(keyCode, mods, machine: &machine, actions: &actions)
    }

    /// То же, и что сделано на Mac (`actions`: горячие клавиши Mac Utils, переключатель программ).
    package static func strokes(_ keyCode: Int64, _ mods: KeyMods, repeats: Int = 0, machine: inout MoonlightKeysMachine,
                                actions: inout [MoonlightKeyAction]) -> [KeyStroke] {
        apply(input(keyCode, mods, repeats: repeats), machine: &machine, actions: &actions)
    }

    /// События с клавиатуры: модификаторы по одному (⌘, ⌃, ⌥, ⇧), клавиша (и `repeats` автоповторов), отпускания.
    package static func input(_ keyCode: Int64, _ mods: KeyMods, repeats: Int = 0) -> [KeyStroke] {
        var input: [KeyStroke] = []
        var held: UInt64 = 0
        let modifierKeys: [(KeyMods, Int64)] = [(.command, MoonlightKeys.keyLeftCommand), (.control, 59), (.option, 58), (.shift, 56)]
        for (mod, code) in modifierKeys where mods.contains(mod) {
            held |= mod.flags
            input.append(KeyStroke(.flags, code, held))
        }
        if keyCode >= 0 {
            input.append(KeyStroke(.down, keyCode, held))
            input += Array(repeating: KeyStroke(.down, keyCode, held, isRepeat: true), count: max(0, repeats))
            input.append(KeyStroke(.up, keyCode, held))
        }
        for (mod, code) in modifierKeys.reversed() where mods.contains(mod) {
            held &= ~mod.flags
            input.append(KeyStroke(.flags, code, held))
        }
        return input
    }

    /// Через машину, как перехват (придержанные модификаторы машина вкладывает в `.replace` перед событием).
    private static func apply(_ input: [KeyStroke], machine: inout MoonlightKeysMachine, actions: inout [MoonlightKeyAction]) -> [KeyStroke] {
        var output: [KeyStroke] = []
        for stroke in input {
            let action = machine.process(stroke, front: true, synthetic: false)
            switch action {
            case .pass: output.append(stroke)
            case let .modify(out): output.append(out)
            case let .replace(list): output += list
            case .hotKey, .mac: actions.append(action)
            }
        }
        return output + machine.releaseHeldModifiers()
    }

    /// Сочетание, которое вбросила другая программа на уровне сеанса (Logi Options+: кнопка мыши → ⇧⌘X): нажатие и
    /// отпускание с флагами, без событий модификаторов — во второй перехват (`onlyHotKeys`).
    package static func injected(_ keyCode: Int64, _ mods: KeyMods, machine: inout MoonlightKeysMachine,
                                 actions: inout [MoonlightKeyAction]) -> [KeyStroke] {
        apply([KeyStroke(.down, keyCode, mods.flags), KeyStroke(.up, keyCode, mods.flags)], machine: &machine, actions: &actions)
    }

    private static func machine(control: MoonlightKeysMachine.ControlMode, reserved: [MoonlightReservedKey]) -> MoonlightKeysMachine {
        var machine = MoonlightKeysMachine(enabled: Set(MoonlightShortcut.all.map(\.id)))
        machine.controlMode = control
        machine.reserved = reserved
        return machine
    }

    /// `held` — с клавиатуры, клавишу держат: `repeats` автоповторов.
    package enum Source: Equatable, Sendable { case keyboard, injected, held(repeats: Int) }
    package typealias Case = (title: String, key: Int64, mods: KeyMods, shortcut: MoonlightShortcut?, source: Source)

    /// Случаи: вся таблица (включая выключенные по умолчанию), ⇧⌘Tab, ⌘ отдельно, ⌘ + клавиша вне таблицы, свои горячие
    /// клавиши с клавиатуры и вброшенные другой программой (Logi), ⌘Tab из Logi.
    package static func cases(reserved: [MoonlightReservedKey]) -> [Case] {
        let table: [Case] = MoonlightShortcut.all.map { ($0.title, $0.keyCode, $0.mods, $0, .keyboard) }
        let tab = MoonlightShortcut.all.first { $0.id == "appSwitch" }
        let quit = MoonlightShortcut.all.first { $0.id == "quit" }
        let altTab = MoonlightShortcut.all.first { $0.id == "altTab" }
        let extra: [Case] = [("⇧⌘Tab → программы Mac обратно (на ПК ничего)", KeyCode.tab, [.command, .shift], tab, .keyboard),
                             ("⌘Tab из Logi (сеанс) → программы Mac", KeyCode.tab, .command, tab, .injected),
                             ("⌘Q удержан (4 автоповтора) → Alt+F4 один раз", KeyCode.q, .command, quit, .held(repeats: 4)),
                             ("⌥Tab: Tab удержан (4 автоповтора) → Alt+Tab один шаг", KeyCode.tab, .option, altTab, .held(repeats: 4)),
                             ("⇧⌥Tab: Tab удержан (4 автоповтора) → Alt+Shift+Tab один шаг", KeyCode.tab, [.option, .shift], altTab, .held(repeats: 4)),
                             ("⌘Tab: Tab удержан (4 автоповтора) → переключатель Mac один шаг", KeyCode.tab, .command, tab, .held(repeats: 4)),
                             ("⌘ отдельно → Win", -1, .command, nil, .keyboard), ("⌘E вне таблицы → Win+E", 14, .command, nil, .keyboard),
                             ("как есть: ⌥⇧ отдельно → Alt+Shift на ПК (раскладка Windows)", -1, [.option, .shift], nil, .keyboard)]
        // ⌥ + клавиша, которая не горячая клавиша Mac Utils: ⌥ придержан и уходит перед ней — Alt+клавиша, как было.
        let plainOption = [KeyCode.r, KeyCode.y, KeyCode.u, KeyCode.i, KeyCode.p].first { code in
            MoonlightReservedKey.find(keyCode: code, flags: KeyMods.option.flags, in: reserved) == nil
                && MoonlightShortcut.match(keyCode: code, flags: KeyMods.option.flags, enabled: Set(MoonlightShortcut.all.map(\.id))) == nil
        }
        let option: [Case] = plainOption.map { [("как есть: ⌥ + клавиша \($0) → Alt+клавиша", $0, .option, nil, .keyboard)] } ?? []
        let heldHotKey: [Case] = reserved.first.map { [("горячая клавиша Mac Utils \($0.id) удержана (4 автоповтора) → действие один раз", $0.keyCode, $0.mods, nil, .held(repeats: 4))] } ?? []
        return table + extra + option + heldHotKey
            + reserved.map { ("горячая клавиша Mac Utils \($0.id) → действие Mac Utils, на ПК ничего", $0.keyCode, $0.mods, nil, .keyboard) }
            + reserved.map { ("горячая клавиша Mac Utils \($0.id) из Logi (сеанс) → действие Mac Utils", $0.keyCode, $0.mods, nil, .injected) }
    }

    /// Прогон одного случая: что ушло в Moonlight и что сделано на Mac.
    package static func run(_ item: Case, control: MoonlightKeysMachine.ControlMode, reserved: [MoonlightReservedKey],
                            quitSendsAltF4: Bool = true) -> (out: [KeyStroke], actions: [MoonlightKeyAction]) {
        var machine = machine(control: control, reserved: reserved)
        machine.quitSendsAltF4 = quitSendsAltF4
        var actions: [MoonlightKeyAction] = []
        switch item.source {
        case .keyboard:
            let out = strokes(item.key, item.mods, machine: &machine, actions: &actions)
            return (out, actions)
        case let .held(repeats):
            let out = strokes(item.key, item.mods, repeats: repeats, machine: &machine, actions: &actions)
            return (out, actions)
        case .injected:
            machine.onlyHotKeys = true
            let out = injected(item.key, item.mods, machine: &machine, actions: &actions)
            return (out, actions)
        }
    }

    /// Что ушло на ПК кроме нажатия ⇧ (её Moonlight отправит и так, в Windows отдельно она ничего не делает): клавиши и Win.
    private static func leaked(_ out: [KeyStroke]) -> [KeyStroke] {
        out.filter { $0.kind != .flags || $0.keyCode == MoonlightKeys.keyLeftCommand || KeyFlags.has($0.flags, KeyFlags.command) }
    }

    private static func describe(_ action: MoonlightKeyAction) -> String {
        switch action {
        case let .hotKey(id): return "горячая клавиша \(id)"
        case let .mac(mac): return mac.reverse ? "переключатель программ (обратно)" : "переключатель программ"
        default: return "\(action)"
        }
    }

    /// Строки «вход → выход» для режима Ctrl.
    package static func lines(reserved: [MoonlightReservedKey], control: MoonlightKeysMachine.ControlMode = .press) -> [String] {
        let quitNothing: Case = ("⌘Q с настройкой «Ничего»", KeyCode.q, .command, MoonlightShortcut.all.first { $0.id == "quit" }, .keyboard)
        return (cases(reserved: reserved) + [quitNothing]).map { item in
            let result = run(item, control: control, reserved: reserved, quitSendsAltF4: item.title != quitNothing.title)
            let out = result.out.isEmpty ? "ничего" : result.out.map(\.description).joined(separator: ", ")
            let mac = result.actions.map(describe).joined(separator: ", ")
            return "клавиши Moonlight, самопроверка (Ctrl \(control.rawValue)): \(item.title): \(out)\(mac.isEmpty ? "" : "; на Mac: " + mac)"
        }
    }

    /// Что не так: по каждому случаю ожидаемый результат. Пусто — всё верно.
    package static func failures(reserved: [MoonlightReservedKey]) -> [String] {
        var problems: [String] = []
        for control in [MoonlightKeysMachine.ControlMode.press, .flags] {
            for item in cases(reserved: reserved) {
                let (out, actions) = run(item, control: control, reserved: reserved)
                let tag = "Ctrl \(control.rawValue), \(item.title)"
                // Удержание: автоповтор на ПК не уходит — клавиша нажата там один раз.
                if case .held = item.source {
                    let downs = out.filter { $0.kind == .down && $0.keyCode == item.key }.count
                    if downs > 1 { problems.append("\(tag): автоповтор ушёл на ПК (\(downs) нажатий)") }
                }
                if let shortcut = item.shortcut {
                    switch shortcut.output {
                    case .combo:
                        guard let expected = shortcut.translated(KeyStroke(.down, item.key, item.mods.flags)) else { continue }
                        if !out.contains(expected) { problems.append("\(tag): нет \(expected)") }
                        // Тап (⌥Tab): нажатие и сразу отпускание; настоящее отпускание на ПК не уходит второй раз.
                        if shortcut.tapsKey {
                            let tap = [expected, KeyStroke(.up, expected.keyCode, expected.flags)]
                            if !out.indices.contains(where: { Array(out.dropFirst($0).prefix(2)) == tap }) { problems.append("\(tag): не тап") }
                            if out.filter({ $0.kind == .up && $0.keyCode == item.key }).count != 1 { problems.append("\(tag): отпускание ушло не один раз") }
                        }
                        if out.contains(where: { KeyFlags.has($0.flags, KeyFlags.command) }) { problems.append("\(tag): ушла ⌘ (Win)") }
                        if control == .press, KeyFlags.has(expected.flags, KeyFlags.control),
                           !out.contains(where: { $0.kind == .flags && $0.keyCode == KeyCode.leftControl && KeyFlags.has($0.flags, KeyFlags.control) }) {
                            problems.append("\(tag): Ctrl не нажат отдельным событием")
                        }
                    case let .strokes(list):
                        if !(out.count >= list.count && out.indices.contains { start in Array(out.dropFirst(start).prefix(list.count)) == list }) {
                            problems.append("\(tag): нет последовательности")
                        }
                    case .block where shortcut.id == "quit":
                        // ⌘Q по умолчанию — Alt+F4, ⌥ настоящим нажатием; Win не нажата.
                        if out != MoonlightShortcut.altF4 { problems.append("\(tag): не Alt+F4") }
                    case .block:
                        if !out.isEmpty { problems.append("\(tag): что-то ушло") }
                    case .mac:
                        let sent = leaked(out)
                        if !sent.isEmpty { problems.append("\(tag): на ПК ушло \(sent.map(\.description).joined(separator: ", "))") }
                        let reverse = item.mods.contains(.shift)
                        if actions != [.mac(.appSwitcher(reverse: reverse))] { problems.append("\(tag): переключатель программ Mac не вызван") }
                    }
                } else if item.key < 0 || item.title.hasPrefix("как есть") {
                    // Модификаторы отдельно (⌘ — Win, ⌥⇧ — раскладка) и ⌥ + обычная клавиша — на ПК всё, как нажали.
                    if out != input(item.key, item.mods) { problems.append("\(tag): не как есть — \(out.map(\.description).joined(separator: ", "))") }
                } else if item.title.hasPrefix("горячая") {
                    // Moonlight с захватом выключил глобальные горячие клавиши — ловим сами: на ПК ничего, действие на Mac.
                    // С клавиатуры — ни клавиша, ни её ⌃⌥⇧ (⌥⇧ на Windows — смена раскладки, ревью #239).
                    let sent = item.source == .injected ? leaked(out) : out
                    if !sent.isEmpty { problems.append("\(tag): на ПК ушло \(sent.map(\.description).joined(separator: ", "))") }
                    guard let key = MoonlightReservedKey.find(keyCode: item.key, flags: item.mods.flags, in: reserved) else { continue }
                    if actions != [.hotKey(key.id)] { problems.append("\(tag): действие Mac Utils не вызвано") }
                } else if out.first != KeyStroke(.flags, MoonlightKeys.keyLeftCommand, KeyMods.command.flags) {
                    problems.append("\(tag): ⌘ вне таблицы — не Win+клавиша")
                }
            }
        }
        // ⌘Q с настройкой «Ничего» — на ПК ничего (и Moonlight не закрывается).
        if let quit = MoonlightShortcut.all.first(where: { $0.id == "quit" }),
           !run((quit.title, KeyCode.q, .command, quit, .keyboard), control: .press, reserved: reserved, quitSendsAltF4: false).out.isEmpty {
            problems.append("⌘Q с настройкой «Ничего»: что-то ушло")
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
            output(problems.isEmpty ? "самопроверка: всё верно (\(MoonlightShortcut.all.count) замен, \(MoonlightKeysSelfTest.cases(reserved: keys).count) случаев, оба режима Ctrl)" : "самопроверка: ошибок \(problems.count)")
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
