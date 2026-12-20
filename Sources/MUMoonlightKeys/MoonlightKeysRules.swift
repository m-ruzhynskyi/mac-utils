import CoreGraphics
import Foundation

/// Клавиатура Mac в Moonlight (MOON-2): ⌘-сочетания Mac → Ctrl-сочетания на ПК. В Moonlight ⌘ уходит на ПК как Win,
/// поэтому ⌘C там — Win+C. Только когда впереди Moonlight; сопоставление по коду клавиши (русская и украинская раскладки).
package enum MoonlightKeys {
    package static let bundleID = "com.moonlight-stream.Moonlight"
    /// Пометка своих (синтетических) событий: свой tap их не трогает.
    package static let marker: Int64 = 0x4D_55_4D_4C  // «MUML»

    package static let keyLeftCommand: Int64 = 55

    /// Своё событие: пометка в `eventSourceUserData` или (второй признак, если пометка не дошла через HID) отправитель —
    /// этот процесс (`eventSourceUnixProcessID`). Свои события перехват не трогает — без петли.
    package static func isOwn(userData: Int64, sourcePID: Int64, ownPID: Int64 = Int64(getpid())) -> Bool {
        userData == marker || (sourcePID != 0 && sourcePID == ownPID)
    }
    package static let keyRightCommand: Int64 = 54
}

/// Флаги события (`CGEventFlags.rawValue`) — только нужные биты, вместе с битами левой/правой клавиши (NX_DEVICE*KEYMASK).
package enum KeyFlags {
    package static let command: UInt64 = 0x10_0000
    package static let shift: UInt64 = 0x2_0000
    package static let control: UInt64 = 0x4_0000
    package static let option: UInt64 = 0x8_0000
    /// fn (`maskSecondaryFn`): у настоящих событий F1–F12 и стрелок.
    package static let secondaryFn: UInt64 = 0x80_0000
    static let leftControl: UInt64 = 0x0001
    static let leftShift: UInt64 = 0x0002
    static let leftCommand: UInt64 = 0x0008
    static let rightCommand: UInt64 = 0x0010
    static let leftOption: UInt64 = 0x0020
    static let rightShift: UInt64 = 0x0004
    static let rightOption: UInt64 = 0x0040
    static let rightControl: UInt64 = 0x2000

    /// Все биты модификаторов (общие и левые/правые), которые замена переписывает.
    static let modifiers: UInt64 = command | shift | control | option | leftControl | leftShift | leftCommand | rightCommand
        | leftOption | rightShift | rightOption | rightControl
    static let commandBits: UInt64 = command | leftCommand | rightCommand

    package static func has(_ flags: UInt64, _ bit: UInt64) -> Bool { flags & bit != 0 }
}

/// Одно событие клавиатуры без системы: нажатие, отпускание или смена модификатора.
package struct KeyStroke: Equatable, Sendable, CustomStringConvertible {
    package enum Kind: String, Sendable { case down, up, flags }
    package var kind: Kind
    package var keyCode: Int64
    package var flags: UInt64
    /// Автоповтор удержанной клавиши (`keyboardEventAutorepeat == 1`), только у нажатия.
    package var isRepeat: Bool

    package init(_ kind: Kind, _ keyCode: Int64, _ flags: UInt64, isRepeat: Bool = false) {
        self.kind = kind
        self.keyCode = keyCode
        self.flags = flags
        self.isRepeat = isRepeat
    }

    /// Клавиша-модификатор: её бит (левой или правой) и общий бит семейства. nil — не модификатор (или Caps Lock, Fn).
    static func modifierBits(_ keyCode: Int64) -> (device: UInt64, family: UInt64, sides: UInt64)? {
        switch keyCode {
        case 56: return (KeyFlags.leftShift, KeyFlags.shift, KeyFlags.leftShift | KeyFlags.rightShift)
        case 60: return (KeyFlags.rightShift, KeyFlags.shift, KeyFlags.leftShift | KeyFlags.rightShift)
        case 58: return (KeyFlags.leftOption, KeyFlags.option, KeyFlags.leftOption | KeyFlags.rightOption)
        case 61: return (KeyFlags.rightOption, KeyFlags.option, KeyFlags.leftOption | KeyFlags.rightOption)
        case 59: return (KeyFlags.leftControl, KeyFlags.control, KeyFlags.leftControl | KeyFlags.rightControl)
        case 62: return (KeyFlags.rightControl, KeyFlags.control, KeyFlags.leftControl | KeyFlags.rightControl)
        case MoonlightKeys.keyLeftCommand: return (KeyFlags.leftCommand, KeyFlags.command, KeyFlags.leftCommand | KeyFlags.rightCommand)
        case MoonlightKeys.keyRightCommand: return (KeyFlags.rightCommand, KeyFlags.command, KeyFlags.leftCommand | KeyFlags.rightCommand)
        default: return nil
        }
    }

    /// Смена модификатора — нажатие (true) или отпускание (false); nil — не модификатор. По биту своей стороны, а если
    /// битов сторон в событии нет вовсе (вброшенное событие) — по общему биту.
    var modifierDown: Bool? {
        guard kind == .flags, let bits = Self.modifierBits(keyCode) else { return nil }
        if flags & bits.sides != 0 { return KeyFlags.has(flags, bits.device) }
        return KeyFlags.has(flags, bits.family)
    }

    package static func modifierText(_ flags: UInt64) -> String {
        var parts: [String] = []
        if KeyFlags.has(flags, KeyFlags.control) { parts.append("Ctrl") }
        if KeyFlags.has(flags, KeyFlags.option) { parts.append("Alt") }
        if KeyFlags.has(flags, KeyFlags.shift) { parts.append("Shift") }
        if KeyFlags.has(flags, KeyFlags.command) { parts.append("⌘") }
        return parts.isEmpty ? "—" : parts.joined(separator: "+")
    }
}

/// Модификаторы сочетания.
package struct KeyMods: OptionSet, Equatable, Sendable, Hashable {
    package let rawValue: Int
    package init(rawValue: Int) { self.rawValue = rawValue }
    package static let command = KeyMods(rawValue: 1)
    package static let shift = KeyMods(rawValue: 2)
    package static let control = KeyMods(rawValue: 4)
    package static let option = KeyMods(rawValue: 8)

    package init(flags: UInt64) {
        var mods: KeyMods = []
        if KeyFlags.has(flags, KeyFlags.command) { mods.insert(.command) }
        if KeyFlags.has(flags, KeyFlags.shift) { mods.insert(.shift) }
        if KeyFlags.has(flags, KeyFlags.control) { mods.insert(.control) }
        if KeyFlags.has(flags, KeyFlags.option) { mods.insert(.option) }
        self = mods
    }

    /// Флаги события (общие и левой клавиши).
    package var flags: UInt64 {
        var flags: UInt64 = 0
        if contains(.command) { flags |= KeyFlags.command | KeyFlags.leftCommand }
        if contains(.shift) { flags |= KeyFlags.shift | KeyFlags.leftShift }
        if contains(.control) { flags |= KeyFlags.control | KeyFlags.leftControl }
        if contains(.option) { flags |= KeyFlags.option | KeyFlags.leftOption }
        return flags
    }
}

/// Коды клавиш (по коду, а не по символу — работает в русской и украинской раскладке).
package enum KeyCode {
    package static let a: Int64 = 0, s: Int64 = 1, d: Int64 = 2, f: Int64 = 3, h: Int64 = 4, z: Int64 = 6, x: Int64 = 7
    package static let c: Int64 = 8, v: Int64 = 9, b: Int64 = 11, q: Int64 = 12, w: Int64 = 13, r: Int64 = 15, y: Int64 = 16
    package static let t: Int64 = 17, four: Int64 = 21, equal: Int64 = 24, minus: Int64 = 27, zero: Int64 = 29, o: Int64 = 31
    package static let u: Int64 = 32, i: Int64 = 34, p: Int64 = 35, l: Int64 = 37, k: Int64 = 40, slash: Int64 = 44, n: Int64 = 45
    package static let m: Int64 = 46, tab: Int64 = 48, space: Int64 = 49, backspace: Int64 = 51
    package static let home: Int64 = 115, end: Int64 = 119, f4: Int64 = 118
    package static let left: Int64 = 123, right: Int64 = 124, down: Int64 = 125, up: Int64 = 126
    package static let leftControl: Int64 = 59
    package static let leftOption: Int64 = 58
}

/// Горячая клавиша самой Mac Utils (снимок экрана и другие) — её текущее значение из настроек. Пока впереди Moonlight,
/// она не переписывается и не уходит в Moonlight: срабатывает инструмент Mac Utils (дополнение 28.11: скриншот).
package struct MoonlightReservedKey: Equatable, Sendable {
    package let id: UInt32
    package let keyCode: Int64
    package let mods: KeyMods

    package init(id: UInt32, keyCode: Int64, mods: KeyMods) {
        self.id = id
        self.keyCode = keyCode
        self.mods = mods
    }

    /// Из сочетания Carbon (`LayoutHotKey`: cmdKey 0x100, shiftKey 0x200, optionKey 0x800, controlKey 0x1000).
    package init(id: UInt32, keyCode: Int, carbonModifiers: Int) {
        var mods: KeyMods = []
        if carbonModifiers & 0x0100 != 0 { mods.insert(.command) }
        if carbonModifiers & 0x0200 != 0 { mods.insert(.shift) }
        if carbonModifiers & 0x0800 != 0 { mods.insert(.option) }
        if carbonModifiers & 0x1000 != 0 { mods.insert(.control) }
        self.init(id: id, keyCode: Int64(keyCode), mods: mods)
    }

    package static func find(keyCode: Int64, flags: UInt64, in keys: [MoonlightReservedKey]) -> MoonlightReservedKey? {
        let mods = KeyMods(flags: flags)
        return keys.first { $0.keyCode == keyCode && $0.mods == mods }
    }
}

/// Одна замена из утверждённой таблицы (`.audit/keys-moonlight-approved.md`).
package struct MoonlightShortcut: Equatable, Sendable, Identifiable {
    package enum Group: Sendable, CaseIterable {
        case command, text, system

        /// Заголовок группы на странице «Клавиатура Mac в Moonlight».
        package var title: String {
            switch self {
            case .command: return "⌘ → Ctrl"
            case .text: return L("Текст и курсор")
            case .system: return L("Окна и система")
            }
        }
    }

    package enum Output: Equatable, Sendable {
        /// Та же клавиша события, другой код и модификаторы — меняется на месте.
        case combo(keyCode: Int64, mods: KeyMods)
        /// Последовательность нажатий на ПК (⌘⌫ → Shift+Home, Backspace; Win+L; Win+Shift+S).
        case strokes([KeyStroke])
        /// Ничего не отправлять (⌘Q с настройкой «Ничего»; по умолчанию ⌘Q — Alt+F4 на ПК, `quitSendsAltF4`).
        case block
        /// На ПК ничего, сделать на Mac (⌘Tab — переключатель программ Mac).
        case mac(MoonlightMacAction)
    }

    package let id: String
    /// Подпись в настройках: «⌘C → Ctrl+C». Ключ перевода (`LK`) — переводится при показе.
    private let titleKey: String
    package var title: String { LT(titleKey) }
    package let group: Group
    package let keyCode: Int64
    /// Модификаторы на Mac (точно; ⇧ — по `keepsShift`).
    package let mods: KeyMods
    /// ⇧ необязательна и переносится на ПК (выделение: ⇧⌘← → Shift+Home).
    package let keepsShift: Bool
    package let output: Output
    package let enabledByDefault: Bool

    /// Один раз на нажатие, автоповтор поглощается (ревью #239, «Заодно» 1): удержанный ⌘Q слал бы Alt+F4 на каждый
    /// повтор — пять закрытых программ Windows, потом окно «Завершение работы». Так же Win+L, Win+Shift+S и
    /// переключатель программ. Замены-сочетания (⌘Z, ⌘V, стрелки) и ⌘⌫ повторяются, как на Mac.
    /// В Moonlight как есть не уходит никогда, даже без придержанной ⌘: ⌘Q (Moonlight не закрывается), ⌘Tab (на ПК ничего).
    var neverReachesMoonlight: Bool {
        switch output {
        case .block, .mac: return true
        case .combo, .strokes: return false
        }
    }

    package var oncePerPress: Bool {
        switch output {
        // ⌥Tab: ⌥ держат, каждое нажатие Tab — ровно один шаг Alt+Tab; автоповтор гнал выбор окна на ПК.
        case .combo: return tapsKey
        case .strokes: return id != "deleteLine"
        case .block, .mac: return true
        }
    }

    package init(_ id: String, _ title: String, _ group: Group, key: Int64, mods: KeyMods, keepsShift: Bool = false,
                 output: Output, on: Bool = true) {
        self.id = id
        titleKey = title
        self.group = group
        keyCode = key
        self.mods = mods
        self.keepsShift = keepsShift
        self.output = output
        enabledByDefault = on
    }

    static func ctrl(_ id: String, _ label: String, _ key: Int64, mac: String? = nil) -> MoonlightShortcut {
        MoonlightShortcut(id, "⌘\(mac ?? label) → Ctrl+\(label)", .command, key: key, mods: .command,
                          output: .combo(keyCode: key, mods: .control))
    }

    /// Клавиша уходит на ПК коротким тапом (нажатие и сразу отпускание своими событиями), её настоящее отпускание
    /// поглощается: ⌥Tab. Пока Tab нажат на ПК, Sunshine сам повторяет клавишу (key repeat) — и Alt+Tab нёсся,
    /// даже когда Mac автоповтор не слал (проверка ca307e4). ⌥ остаётся нажатой — переключатель Windows открыт.
    package var tapsKey: Bool { id == "altTab" }

    static func press(_ code: Int64, _ mods: KeyMods) -> [KeyStroke] {
        [KeyStroke(.down, code, mods.flags), KeyStroke(.up, code, mods.flags)]
    }

    /// Win+L: Ctrl, если держат, отпустить на ПК; ⌘ (Win) нажать, L, ⌘ отпустить.
    package static let winL: [KeyStroke] = [KeyStroke(.flags, KeyCode.leftControl, 0),
                                            KeyStroke(.flags, MoonlightKeys.keyLeftCommand, KeyMods.command.flags)]
        + press(KeyCode.l, .command) + [KeyStroke(.flags, MoonlightKeys.keyLeftCommand, 0)]
    /// Win+Shift+S (снимок области на ПК).
    /// Win+клавиша, пока держат ⌥ (⌥⌘R, ⌥⌘D): Alt, если дошёл до ПК, сначала отпустить, ⌘ (Win) нажать, клавиша, ⌘ отпустить.
    static func winWhileOptionHeld(_ code: Int64) -> [KeyStroke] {
        [KeyStroke(.flags, KeyCode.leftOption, 0), KeyStroke(.flags, MoonlightKeys.keyLeftCommand, KeyMods.command.flags)]
            + press(code, .command) + [KeyStroke(.flags, MoonlightKeys.keyLeftCommand, 0)]
    }
    /// Win+R — окно «Выполнить».
    package static let winR = winWhileOptionHeld(KeyCode.r)
    /// Win+D — рабочий стол (свернуть всё; ещё раз — вернуть окна).
    package static let winD = winWhileOptionHeld(KeyCode.d)
    package static let winShiftS: [KeyStroke] = [KeyStroke(.flags, MoonlightKeys.keyLeftCommand, KeyMods([.command, .shift]).flags)]
        + press(KeyCode.s, [.command, .shift]) + [KeyStroke(.flags, MoonlightKeys.keyLeftCommand, KeyMods.shift.flags)]

    package static let all: [MoonlightShortcut] = [
        // 1. ⌘ → Ctrl
        ctrl("copy", "C", KeyCode.c), ctrl("paste", "V", KeyCode.v), ctrl("cut", "X", KeyCode.x), ctrl("undo", "Z", KeyCode.z),
        MoonlightShortcut("redo", "⇧⌘Z → Ctrl+Y", .command, key: KeyCode.z, mods: [.command, .shift],
                          output: .combo(keyCode: KeyCode.y, mods: .control)),
        ctrl("selectAll", "A", KeyCode.a), ctrl("save", "S", KeyCode.s), ctrl("find", "F", KeyCode.f), ctrl("print", "P", KeyCode.p),
        ctrl("new", "N", KeyCode.n), ctrl("newTab", "T", KeyCode.t), ctrl("close", "W", KeyCode.w),
        MoonlightShortcut("reopenTab", "⇧⌘T → Ctrl+Shift+T", .command, key: KeyCode.t, mods: [.command, .shift],
                          output: .combo(keyCode: KeyCode.t, mods: [.control, .shift])),
        ctrl("reload", "R", KeyCode.r), ctrl("address", "L", KeyCode.l),
        ctrl("bold", "B", KeyCode.b), ctrl("italic", "I", KeyCode.i), ctrl("underline", "U", KeyCode.u),
        ctrl("link", "K", KeyCode.k), ctrl("comment", "/", KeyCode.slash), ctrl("bookmark", "D", KeyCode.d), ctrl("open", "O", KeyCode.o),
        MoonlightShortcut("zoomIn", "⌘+ → Ctrl+=", .command, key: KeyCode.equal, mods: .command, keepsShift: true,
                          output: .combo(keyCode: KeyCode.equal, mods: .control)),
        MoonlightShortcut("zoomOut", "⌘− → Ctrl+−", .command, key: KeyCode.minus, mods: .command,
                          output: .combo(keyCode: KeyCode.minus, mods: .control)),
        MoonlightShortcut("zoomReset", "⌘0 → Ctrl+0", .command, key: KeyCode.zero, mods: .command,
                          output: .combo(keyCode: KeyCode.zero, mods: .control)),
        // 2. Текст и курсор (с ⇧ — выделение)
        MoonlightShortcut("lineStart", "⌘← → Home", .text, key: KeyCode.left, mods: .command, keepsShift: true,
                          output: .combo(keyCode: KeyCode.home, mods: [])),
        MoonlightShortcut("lineEnd", "⌘→ → End", .text, key: KeyCode.right, mods: .command, keepsShift: true,
                          output: .combo(keyCode: KeyCode.end, mods: [])),
        MoonlightShortcut("docStart", "⌘↑ → Ctrl+Home", .text, key: KeyCode.up, mods: .command, keepsShift: true,
                          output: .combo(keyCode: KeyCode.home, mods: .control)),
        MoonlightShortcut("docEnd", "⌘↓ → Ctrl+End", .text, key: KeyCode.down, mods: .command, keepsShift: true,
                          output: .combo(keyCode: KeyCode.end, mods: .control)),
        MoonlightShortcut("wordLeft", "⌥← → Ctrl+←", .text, key: KeyCode.left, mods: .option, keepsShift: true,
                          output: .combo(keyCode: KeyCode.left, mods: .control)),
        MoonlightShortcut("wordRight", "⌥→ → Ctrl+→", .text, key: KeyCode.right, mods: .option, keepsShift: true,
                          output: .combo(keyCode: KeyCode.right, mods: .control)),
        MoonlightShortcut("deleteWord", "⌥⌫ → Ctrl+Backspace", .text, key: KeyCode.backspace, mods: .option,
                          output: .combo(keyCode: KeyCode.backspace, mods: .control)),
        MoonlightShortcut("deleteLine", "⌘⌫ → Shift+Home, Backspace", .text, key: KeyCode.backspace, mods: .command,
                          output: .strokes(press(KeyCode.home, .shift) + press(KeyCode.backspace, []))),
        // 3. Окна и система
        MoonlightShortcut("quit", LK("⌘Q → Alt+F4 (Moonlight не закрывается)"), .system, key: KeyCode.q, mods: .command, output: .block),
        MoonlightShortcut("lock", "⌃⌘Q → Win+L", .system, key: KeyCode.q, mods: [.command, .control], output: .strokes(winL)),
        // ⌘R и ⌘D остаются Ctrl+R и Ctrl+D (обновить, закладка); Win+R и Win+D — с ⌥.
        MoonlightShortcut("run", "⌥⌘R → Win+R", .system, key: KeyCode.r, mods: [.command, .option], output: .strokes(winR)),
        MoonlightShortcut("showDesktop", "⌥⌘D → Win+D", .system, key: KeyCode.d, mods: [.command, .option], output: .strokes(winD)),
        // Тест 321925a: Moonlight с «захватом системных сочетаний» выключает все глобальные горячие клавиши (SDL:
        // `CGSSetGlobalHotKeyOperatingMode` → disable, `.audit/moonlight.md`) — системный ⌘Tab не появляется, с Mac не
        // выйти. ⌘Tab делает сам перехват: переключатель программ Mac, на ПК ничего. ⌥Tab — отдельно, Alt+Tab на ПК.
        MoonlightShortcut("appSwitch", LK("⌘Tab → программы Mac (на ПК ничего)"), .system, key: KeyCode.tab, mods: .command, keepsShift: true,
                          output: .mac(.appSwitcher)),
        MoonlightShortcut("altTab", LK("⌥Tab → Alt+Tab на ПК"), .system, key: KeyCode.tab, mods: .option, keepsShift: true,
                          output: .combo(keyCode: KeyCode.tab, mods: .option)),
        // ⇧⌘4 — ещё и системный снимок Mac: по умолчанию выключено, пока пользователь не решит по прототипу
        // (в прототипе включено — `MoonlightKeysProbe`).
        MoonlightShortcut("snip", "⇧⌘4 → Win+Shift+S", .system, key: KeyCode.four, mods: [.command, .shift], output: .strokes(winShiftS),
                          on: false),
    ]

    /// Остаются на Mac (на ПК не идут): ⌘Space, ⌘H, ⌘M. ⌘Tab — своя строка таблицы (`appSwitch`): переключатель Mac
    /// делает сам перехват. «Рабочий стол ПК» (⌃⌥⌘W, меняется в настройках) — сочетание Mac Utils: его ловит перехват (reservedKeys).
    package static let stayOnMac: [(keyCode: Int64, mods: KeyMods)] = [
        (KeyCode.space, .command), (KeyCode.h, .command), (KeyCode.m, .command),
    ]


    package static var defaultEnabled: Set<String> { Set(all.filter(\.enabledByDefault).map(\.id)) }

    /// Включённые замены: по умолчанию и свои вкл/выкл пользователя (id → Bool; незнакомые id не мешают).
    package static func enabled(overrides: [String: Bool]) -> Set<String> {
        Set(all.filter { overrides[$0.id] ?? $0.enabledByDefault }.map(\.id))
    }

    /// Alt+F4 на ПК — ⌘Q по умолчанию (закрыть программу Windows, как ⌘Q на Mac). ⌥ — настоящим нажатием:
    /// SDL берёт модификаторы из `flagsChanged`, флаг в событии клавиши он не видит (ревью #227, п. 2).
    package static let altF4: [KeyStroke] = [KeyStroke(.flags, KeyCode.leftOption, KeyMods.option.flags)]
        + press(KeyCode.f4, .option) + [KeyStroke(.flags, KeyCode.leftOption, 0)]

    /// Замена для нажатия: модификаторы совпадают точно (⇧ — необязательна, если `keepsShift`).
    package static func match(keyCode: Int64, flags: UInt64, enabled: Set<String>, table: [MoonlightShortcut] = all) -> MoonlightShortcut? {
        let mods = KeyMods(flags: flags)
        return table.first { shortcut in
            guard shortcut.keyCode == keyCode, enabled.contains(shortcut.id) else { return false }
            return shortcut.keepsShift ? mods.subtracting(.shift) == shortcut.mods : mods == shortcut.mods
        }
    }

    package static func staysOnMac(keyCode: Int64, flags: UInt64) -> Bool {
        let mods = KeyMods(flags: flags)
        return stayOnMac.contains { $0.keyCode == keyCode && $0.mods == mods }
    }

    /// Событие на ПК для `.combo`: модификаторы Mac убраны, нужные поставлены (⇧ — если её держат и она переносится);
    /// прочие биты (Fn, цифровой блок у стрелок) — как были.
    package func translated(_ stroke: KeyStroke) -> KeyStroke? {
        guard case let .combo(code, mods) = output else { return nil }
        var target = mods
        if keepsShift, KeyFlags.has(stroke.flags, KeyFlags.shift) { target.insert(.shift) }
        return KeyStroke(stroke.kind, code, (stroke.flags & ~KeyFlags.modifiers) | target.flags)
    }
}

/// Что сделать с событием.
package enum MoonlightKeyAction: Equatable, Sendable {
    /// Пропустить как есть.
    case pass
    /// Поменять событие на месте (код и флаги) и пропустить.
    case modify(KeyStroke)
    /// Поглотить и вместо него отправить эти события по порядку (пусто — просто поглотить).
    case replace([KeyStroke])
    /// Горячая клавиша Mac Utils, которую ловим сами (`ReservedHandling.capture`): поглотить и вызвать действие.
    case hotKey(UInt32)
    /// Выход на Mac (⌘Tab, ⌥Tab): поглотить и сделать на Mac.
    case mac(MoonlightMacAction)
}

/// Что сделать на Mac вместо сочетания, которое Moonlight с захватом не пускает в систему.
package enum MoonlightMacAction: Equatable, Sendable {
    /// Переключатель программ Mac вместо системного ⌘Tab: держите ⌘ и жмите Tab, отпустили ⌘ — выбрано; быстрый
    /// ⌘Tab — прошлая программа. `reverse` — ⇧⌘Tab.
    case appSwitcher
    case appSwitcherReverse

    package static func appSwitcher(reverse: Bool) -> MoonlightMacAction { reverse ? .appSwitcherReverse : .appSwitcher }
    package var reverse: Bool { self == .appSwitcherReverse }
}

/// Как обходиться с горячими клавишами Mac Utils, пока впереди Moonlight.
package enum ReservedHandling: String, Sendable {
    /// Пропустить: сработает обычная горячая клавиша Mac Utils (если Moonlight её не перехватит).
    case pass
    /// Поглотить и вызвать действие самим (по умолчанию): Moonlight с захватом выключает глобальные горячие клавиши.
    /// Когда захвата нет (окно стрима без захвата), система сама забирает нажатие горячей клавиши раньше перехвата —
    /// tap видит только отпускание (журнал 321925a, 10:12:55), так что действие не сработает дважды.
    case capture
}

/// Решение по потоку событий (без системы, для тестов и самопроверки).
///
/// ⌘ в Moonlight — это Win на ПК, и Moonlight отправляет Win сразу при нажатии ⌘. Если потом ⌘C превратить в Ctrl+C,
/// ПК получит «Win нажата и отпущена» — откроется «Пуск». Поэтому (режим `hide`) нажатие ⌘ придерживается:
/// - следом пришла заменяемая клавиша — ⌘ так и не уходит на ПК, клавиша уходит с Ctrl;
/// - пришла другая клавиша — сначала отправляется придержанное ⌘, потом клавиша (⌘K = Win+K, как есть);
/// - ⌘ отпущена без клавиш — ⌘ нажатие и отпускание (Win отдельно, как есть).
/// Режим `pass` (для прототипа) ⌘ не придерживает — чтобы сравнить.
package struct MoonlightKeysMachine: Sendable {
    package enum CommandMode: String, Sendable { case hide, pass }
    /// Как передать Ctrl замены: `flags` — флаг в самом событии клавиши; `press` — настоящее нажатие Ctrl
    /// (`flagsChanged` до клавиши и после неё): SDL в Moonlight берёт модификаторы из своего состояния, а оно
    /// обновляется по `flagsChanged` (ревью #227, п. 2). Прототип сравнивает оба.
    package enum ControlMode: String, Sendable { case flags, press }

    package var enabled: Set<String>
    package var commandMode: CommandMode
    /// Таблица замен: у Moonlight — вся (`MoonlightShortcut.all`), у Windows App — урезанная (`WindowsAppKeys.table`):
    /// то, что Windows App делает сам, в ней не трогается.
    package var table: [MoonlightShortcut] = MoonlightShortcut.all
    /// Горячие клавиши Mac Utils (текущие значения из настроек) — вне таблицы замен.
    package var reserved: [MoonlightReservedKey] = []
    /// ⌘Q в окне стрима: true (по умолчанию) — Alt+F4 на ПК, false — ничего. Moonlight не закрывается никогда.
    package var quitSendsAltF4 = true
    package var reservedHandling: ReservedHandling = .capture
    /// Только горячие клавиши Mac Utils и выход на Mac, без замен (второй перехват — на уровне сеанса: туда свои
    /// сочетания вбрасывает Logi Options+, перехват HID их не видит, журнал 321925a, 10:14:55).
    package var onlyHotKeys = false
    package var controlMode: ControlMode = .flags
    private var capturedKeys: Set<Int64> = []
    /// Свои горячие клавиши, пропущенные как есть: их отпускание — тоже как есть.
    private var passedKeys: Set<Int64> = []
    private var commandHeld: KeyStroke?
    private var commandUsed = false
    private var held: [Int64: MoonlightShortcut] = [:]
    /// Модификаторы, с которых может начаться горячая клавиша Mac Utils (ревью #239, «Заодно» 3): пока не ясно, что
    /// будет дальше, на ПК не отправлены — как ⌘. Иначе ⌥⇧ горячей клавиши дошли бы до Windows и переключили раскладку.
    /// Пришла горячая клавиша — не уходят вовсе (и их отпускание тоже); другая клавиша, кнопка мыши, отпускание или
    /// `modifierHoldLimit` — уходят на ПК, как были, раньше события (`withFlush`).
    private var pendingMods: [KeyStroke] = []
    /// Модификаторы, чьё нажатие досталось горячей клавише: отпускание на ПК тоже не уходит.
    private var swallowedMods: Set<Int64> = []
    /// Придержанные модификаторы, которые пора отправить на ПК вместе с текущим событием (`withFlush`).
    private var flush: [KeyStroke] = []

    /// Сколько придерживать модификатор без следующей клавиши: дольше — на ПК, как есть. Сочетание набирают быстрее,
    /// а в игре удержанные ⇧/⌃/⌥ без других клавиш не должны опаздывать заметно.
    package static let modifierHoldLimit: TimeInterval = 0.3

    package init(enabled: Set<String> = MoonlightShortcut.defaultEnabled, commandMode: CommandMode = .hide) {
        self.enabled = enabled
        self.commandMode = commandMode
    }

    /// Отпускания клавиш, которые на ПК нажаты заменой (⌘C → Ctrl+C, с нажатием Ctrl в режиме `press`), — перед сбросом
    /// состояния: после `reset()` отпускание клавиши ушло бы как есть, а Ctrl (и заменённая клавиша) остались бы нажатыми
    /// на ПК, и Sunshine повторял бы клавишу. Придержанные модификаторы на ПК не уходили — их не отпускаем.
    package mutating func releaseAll() -> [KeyStroke] {
        let strokes = held.sorted { $0.key < $1.key }.flatMap { code, shortcut -> [KeyStroke] in
            guard !shortcut.tapsKey, let out = shortcut.translated(KeyStroke(.up, code, 0)) else { return [] }
            switch deliver(out) {
            case let .modify(stroke): return [stroke]
            case let .replace(list): return list
            default: return []
            }
        }
        reset()
        return strokes
    }

    /// Нажатие этой клавиши машина видела и заменила или поглотила (её отпускание ещё впереди).
    package func tracks(_ keyCode: Int64) -> Bool { held[keyCode] != nil || capturedKeys.contains(keyCode) }

    /// Нажатие поглотили — автоповтор и отпускание тоже никому не достанутся.
    package mutating func capture(_ keyCode: Int64) { capturedKeys.insert(keyCode) }

    /// Автоповтор заменённой клавиши, а модификаторы уже другие (⌘← держат, ⌘ отпустили): ушёл бы другой клавишей, а
    /// отпустится только первая.
    package func repeatChangesReplacement(_ stroke: KeyStroke) -> Bool {
        guard stroke.isRepeat, let shortcut = held[stroke.keyCode] else { return false }
        return MoonlightShortcut.match(keyCode: stroke.keyCode, flags: stroke.flags, enabled: enabled, table: table)?.id != shortcut.id
    }

    /// Окно сеанса потеряло фокус, а клавиша замены ещё нажата: отпускания для ПК — сейчас, настоящие отпускание и
    /// автоповтор потом поглощаются: ни ПК, ни новая программа их не ждут, а удержанный ⌘Q (на ПК он уже отпущен) не
    /// должен закрыть программу Mac.
    package mutating func releaseOnFocusLoss() -> [KeyStroke] {
        held.sorted { $0.key < $1.key }.flatMap { code, shortcut -> [KeyStroke] in
            held.removeValue(forKey: code)
            capturedKeys.insert(code)
            guard !shortcut.tapsKey, let out = shortcut.translated(KeyStroke(.up, code, 0)) else { return [] }
            switch deliver(out) {
            case let .modify(stroke): return [stroke]
            case let .replace(list): return list
            default: return []
            }
        }
    }

    /// Забыть состояние нажатий (tap отключали — события могли пропасть); настройки остаются.
    package mutating func reset() {
        commandHeld = nil
        commandUsed = false
        held.removeAll()
        capturedKeys.removeAll()
        passedKeys.removeAll()
        pendingMods.removeAll()
        swallowedMods.removeAll()
        flush.removeAll()
    }

    /// Есть придержанные модификаторы (перехват ставит таймер `modifierHoldLimit` и отпускает их по кнопке мыши).
    package var holdsModifiers: Bool { !pendingMods.isEmpty }

    /// Отпустить придержанные модификаторы сейчас (кнопка мыши, прокрутка, таймер): вернуть, что отправить на ПК.
    /// Перед кнопкой мыши перехват шлёт их и копию щелчка одной последовательностью своих событий.
    package mutating func releaseHeldModifiers() -> [KeyStroke] {
        flushPending()
        defer { flush.removeAll() }
        return flush
    }

    /// Придержанные модификаторы и само событие — одной последовательностью своих событий, исходное поглощается
    /// (повторное ревью #239): если модификатор отправить своим, а клавишу пропустить как есть, клавиша обгоняет его —
    /// «a» вместо «A», «c» вместо Ctrl+C. Так же, как «⌘ вне таблицы» (`.replace([command, stroke])`).
    private mutating func withFlush(_ action: MoonlightKeyAction, _ stroke: KeyStroke) -> MoonlightKeyAction {
        guard !flush.isEmpty else { return action }
        let event: [KeyStroke]
        switch action {
        case .pass: event = [KeyStroke(stroke.kind, stroke.keyCode, stroke.flags)]
        case let .modify(out): event = [out]
        case let .replace(list): event = list
        case .hotKey, .mac: return action
        }
        defer { flush.removeAll() }
        return .replace(flush + event)
    }

    private mutating func flushPending() {
        flush += pendingMods
        pendingMods.removeAll()
    }

    private mutating func swallowPending() {
        swallowedMods.formUnion(pendingMods.map(\.keyCode))
        pendingMods.removeAll()
    }

    /// С этих модификаторов может начаться горячая клавиша Mac Utils (пока её клавиша не пришла).
    /// С этих модификаторов (⌥ уже нажата, теперь ⌘) начинается включённая замена таблицы с ⌥⌘.
    private func startsOptionCommandShortcut(_ flags: UInt64) -> Bool {
        let mods = KeyMods(flags: flags)
        return table.contains { shortcut in
            enabled.contains(shortcut.id) && shortcut.mods.isSuperset(of: [.command, .option]) && mods.isSubset(of: shortcut.mods)
        }
    }

    /// Одиночный ⇧ не придерживается (06.12): сам по себе на Windows ничего не делает, а придержка превращала каждую
    /// заглавную букву в свои события вместо настоящих — Mac Utils вмешивался в обычный набор текста. Если следом всё же
    /// пришла горячая клавиша (⇧⌘X), на ПК дойдёт только нажатие и отпускание ⇧ — без последствий. ⌃ придерживается, как
    /// ⌥ (меню Windows), ⌘ (Win) и сочетания (⌥⇧ — раскладка): горячие клавиши Mac Utils с ⌃ не должны давать на ПК ничего
    /// (самопроверка со всеми горячими клавишами приложения, `MoonlightKeysGlueTests`).
    package static func holdsAlone(_ mods: KeyMods) -> Bool { mods != .shift }

    private func startsHotKey(_ flags: UInt64) -> Bool {
        guard reservedHandling == .capture, !onlyHotKeys else { return false }
        let mods = KeyMods(flags: flags)
        return !mods.isEmpty && Self.holdsAlone(mods) && reserved.contains { mods.isSubset(of: $0.mods) }
    }

    /// `front` — впереди Moonlight; `synthetic` — своё событие (пометка `MoonlightKeys.marker`).
    package mutating func process(_ stroke: KeyStroke, front: Bool, synthetic: Bool) -> MoonlightKeyAction {
        if synthetic { return .pass }
        if stroke.kind == .up, capturedKeys.remove(stroke.keyCode) != nil { return .replace([]) }
        // Автоповтор пойманной клавиши (горячая клавиша, ⌘Tab) — действие уже сделано один раз.
        if stroke.kind == .down, capturedKeys.contains(stroke.keyCode) { return .replace([]) }
        if onlyHotKeys { return hotKeysOnly(stroke, front: front) }
        if stroke.kind == .up, passedKeys.remove(stroke.keyCode) != nil { return .pass }
        // Автоповтор замены «один раз на нажатие» (⌘Q → Alt+F4, Win+L): поглотить.
        if stroke.kind == .down, let shortcut = held[stroke.keyCode], shortcut.oncePerPress { return .replace([]) }
        // Отпускание заменённой клавиши — той же заменой, даже если Moonlight уже не впереди или ⌘ отпущена раньше.
        if stroke.kind == .up, let shortcut = held.removeValue(forKey: stroke.keyCode) {
            // Последовательность (⌘⌫, Win+L) и тап (⌥Tab) уже отправлены целиком, ⌘Q не отправляется — отпускание поглощаем.
            if shortcut.tapsKey { return .replace([]) }
            return shortcut.translated(stroke).map(deliver) ?? .replace([])
        }
        guard front else {
            commandHeld = nil
            commandUsed = false
            pendingMods.removeAll()
            return .pass
        }
        switch stroke.kind {
        case .flags:
            return withFlush(flagsChanged(stroke), stroke)
        case .down:
            let action = keyDown(stroke)
            // Горячая клавиша или выход на Mac — придержанные модификаторы на ПК не уходят; иначе — раньше клавиши.
            switch action {
            case .hotKey, .mac: swallowPending()
            default: flushPending()
            }
            return withFlush(action, stroke)
        case .up:
            if commandHeld != nil { return .modify(KeyStroke(.up, stroke.keyCode, stroke.flags & ~KeyFlags.commandBits)) }
            return .pass
        }
    }

    private mutating func keyDown(_ stroke: KeyStroke) -> MoonlightKeyAction {
        let usesCommand = KeyFlags.has(stroke.flags, KeyFlags.command)
        if let key = MoonlightReservedKey.find(keyCode: stroke.keyCode, flags: stroke.flags, in: reserved) {
            // Своя горячая клавиша (скриншот): не заменяем, Win на ПК не нажимаем (⌘ остаётся придержанной).
            if usesCommand { commandUsed = true }
            guard reservedHandling == .capture else {
                passedKeys.insert(stroke.keyCode)
                return .pass
            }
            capturedKeys.insert(stroke.keyCode)
            // Автоповтор, нажатие которого не видели (перехват сбрасывали): действие не повторять.
            return stroke.isRepeat ? .replace([]) : .hotKey(key.id)
        }
        if let shortcut = MoonlightShortcut.match(keyCode: stroke.keyCode, flags: stroke.flags, enabled: enabled, table: table),
           !usesCommand || commandMode == .pass || commandHeld != nil || shortcut.neverReachesMoonlight {
            // ⌘ уже ушла на ПК (⌥⌘ …) или нажатие ⌘ потерялось при сбросе перехвата: ⌘Q всё равно не в Moonlight, но и
            // Alt+F4 не шлём — на ПК может быть нажата Win.
            let commandSent = usesCommand && commandMode == .hide && commandHeld == nil
            if usesCommand { commandUsed = true }
            held[stroke.keyCode] = shortcut
            if stroke.isRepeat, shortcut.oncePerPress {
                if case .mac = shortcut.output {
                    held.removeValue(forKey: stroke.keyCode)
                    capturedKeys.insert(stroke.keyCode)
                }
                return .replace([])
            }
            switch shortcut.output {
            case .combo where shortcut.tapsKey:
                guard let down = shortcut.translated(stroke) else { return .pass }
                return .replace([down, KeyStroke(.up, down.keyCode, down.flags)])
            case .combo: return shortcut.translated(stroke).map(deliver) ?? .pass
            case let .strokes(list): return .replace(list)
            case .block: return .replace(shortcut.id == "quit" && quitSendsAltF4 && !commandSent ? MoonlightShortcut.altF4 : [])
            case let .mac(action):
                // ⌘ на ПК так и не нажималась (придержана) — и не уйдёт; отпускание Tab поглощается.
                held.removeValue(forKey: stroke.keyCode)
                capturedKeys.insert(stroke.keyCode)
                return .mac(Self.directed(action, stroke))
            }
        }
        if commandHeld != nil, MoonlightShortcut.staysOnMac(keyCode: stroke.keyCode, flags: stroke.flags) {
            // Остаётся на Mac: ⌘ на ПК не уходит (как будто её не было), событие — как есть.
            commandUsed = true
            return .pass
        }
        if let command = commandHeld {
            // Другая клавиша с ⌘: сначала придержанное ⌘ (Win на ПК), потом она — как есть (⌘K вне таблицы = Win+K).
            commandHeld = nil
            return .replace([command, stroke])
        }
        return .pass
    }

    /// Второй перехват (сеанс): ловит только горячие клавиши Mac Utils и выход на Mac, остальное — как есть.
    /// Нажатия с настоящей клавиатуры сюда не доходят: перехват HID их уже поглотил.
    private mutating func hotKeysOnly(_ stroke: KeyStroke, front: Bool) -> MoonlightKeyAction {
        guard front, stroke.kind == .down else { return .pass }
        if let key = MoonlightReservedKey.find(keyCode: stroke.keyCode, flags: stroke.flags, in: reserved), reservedHandling == .capture {
            capturedKeys.insert(stroke.keyCode)
            return stroke.isRepeat ? .replace([]) : .hotKey(key.id)
        }
        if let shortcut = MoonlightShortcut.match(keyCode: stroke.keyCode, flags: stroke.flags, enabled: enabled, table: table),
           case let .mac(action) = shortcut.output {
            capturedKeys.insert(stroke.keyCode)
            return .mac(Self.directed(action, stroke))
        }
        return .pass
    }

    /// ⇧ — в обратную сторону (⇧⌘Tab).
    private static func directed(_ action: MoonlightMacAction, _ stroke: KeyStroke) -> MoonlightMacAction {
        .appSwitcher(reverse: action.reverse || KeyFlags.has(stroke.flags, KeyFlags.shift))
    }

    /// Заменённая клавиша: флагом в событии или (`press`) с настоящим нажатием Ctrl вокруг неё.
    private func deliver(_ out: KeyStroke) -> MoonlightKeyAction {
        guard controlMode == .press, KeyFlags.has(out.flags, KeyFlags.control) else { return .modify(out) }
        let others = out.flags & ~(KeyFlags.control | KeyFlags.leftControl)
        switch out.kind {
        case .down: return .replace([KeyStroke(.flags, KeyCode.leftControl, out.flags), out])
        case .up: return .replace([out, KeyStroke(.flags, KeyCode.leftControl, others)])
        case .flags: return .modify(out)
        }
    }

    private mutating func flagsChanged(_ stroke: KeyStroke) -> MoonlightKeyAction {
        let isCommandKey = stroke.keyCode == MoonlightKeys.keyLeftCommand || stroke.keyCode == MoonlightKeys.keyRightCommand
        let commandDown = KeyFlags.has(stroke.flags, KeyFlags.command)
        let down = stroke.modifierDown
        // Нажатие модификатора досталось горячей клавише — и отпускание на ПК не уходит.
        if down == false, swallowedMods.remove(stroke.keyCode) != nil { return .replace([]) }
        if down == true { swallowedMods.remove(stroke.keyCode) }
        // Придержанный модификатор отпустили без клавиши (⌥⇧ — раскладка на ПК, ⌥ — меню): на ПК всё, как было.
        if down == false, pendingMods.contains(where: { $0.keyCode == stroke.keyCode }) {
            flushPending()
            return commandHeld != nil && !isCommandKey ? .modify(withoutCommand(stroke)) : .pass
        }
        if isCommandKey, commandMode == .hide {
            // ⌘ после ⌥ — сразу на ПК (Win+Alt+…), кроме начала включённой замены с ⌥⌘ (⌥⌘R → Win+R, ⌥⌘D → Win+D).
            if commandDown, commandHeld == nil, !KeyFlags.has(stroke.flags, KeyFlags.option) || startsOptionCommandShortcut(stroke.flags) {
                commandHeld = stroke
                commandUsed = false
                return .replace([])
            }
            if !commandDown, let command = commandHeld {
                commandHeld = nil
                // Заменили сочетание — ⌘ на ПК так и не нажималась. Нет — ⌘ отдельно: нажатие и отпускание (Win).
                return commandUsed ? .replace([]) : .replace([command, stroke])
            }
            // ⌘ после ⌥ (⌃⌥⌘W): тоже придержать, если с этого начинается горячая клавиша.
            if down == true, startsHotKey(stroke.flags) {
                pendingMods.append(stroke)
                return .replace([])
            }
            flushPending()
            return .pass
        }
        // Прочие модификаторы, пока ⌘ придержана: без ⌘ в флагах, иначе Moonlight нажмёт Win на ПК.
        let out = commandHeld != nil ? withoutCommand(stroke) : stroke
        if down == true, startsHotKey(stroke.flags) {
            pendingMods.append(out)
            return .replace([])
        }
        flushPending()
        return commandHeld != nil ? .modify(out) : .pass
    }

    private func withoutCommand(_ stroke: KeyStroke) -> KeyStroke {
        KeyStroke(.flags, stroke.keyCode, stroke.flags & ~KeyFlags.commandBits)
    }
}
