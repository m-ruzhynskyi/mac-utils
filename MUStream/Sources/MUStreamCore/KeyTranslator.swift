/// Клавіатура Mac → ПК. Без системи: на вході події вікна, на виході натискання для ПК.
///
/// ⌘ і ⌥ самі на ПК не йдуть, доки не зрозуміло навіщо їх натиснули: інакше перед Ctrl+C на ПК прийшло б «Win натиснута
/// й відпущена» — і відкрився б «Пуск», а перед Ctrl+← — «Alt», який вмикає меню програми. Одиночне натискання ⌘ —
/// «Пуск», ⌥ — Alt, ⌥⇧ — Alt+Shift (мова Windows), як у Moonlight з Mac Utils.
///
/// Головне правило: усе, що натиснуто на ПК, записано тут, і `releaseAll()` це відпускає (втрата фокуса, обрив, вихід).
public struct KeyTranslator: Sendable {
    public enum Output: Hashable, Sendable {
        case press(PCKey)
        case release(PCKey)
        case mac(MacAction)
    }

    /// Лишається на Mac.
    public enum MacAction: Hashable, Sendable { case hide, minimize }

    /// «Клавіатура Mac»: ⌘C → Ctrl+C тощо. Вимкнено — клавіші як є, ⌘ = Win.
    public var macKeys: Bool

    /// Сполучення перемикання мови на Mac: на ПК — Win+Space. Порожнє — не перехоплюється.
    public var language = InputSourceKeys(shortcuts: [])

    private struct Held { let key: PCKey; var underCommand: Bool }
    private var held: [UInt16: Held] = [:]
    /// Модифікатори, натиснуті зараз на ПК.
    private var pcMods: Set<PCKey> = []
    /// Фізично натиснуті модифікатори Mac (коди).
    private var physical: Set<UInt16> = []
    /// Кандидат на одиночне натискання ⌘ або ⌥: код і скільки клавіш натиснуто в системі на той момент.
    private var tap: (code: UInt16, keys: UInt64?)?
    /// Тримають лише ⌥ і ⇧, і жодної клавіші між ними: відпускання — Alt+Shift на ПК.
    private var altShift = false

    public init(macKeys: Bool = true) { self.macKeys = macKeys }

    /// Чи натиснуто на ПК хоч щось.
    public var isIdle: Bool { held.isEmpty && pcMods.isEmpty }

    // MARK: Події

    public mutating func keyDown(_ code: UInt16, mods: MacMods, isRepeat: Bool = false) -> [Output] {
        tap = nil
        altShift = false
        reconcile(with: mods)
        var out: [Output] = []
        // Мова: macOS своє сполучення на цей час віддала вікну; на ПК — Win+Space, утримувані ⌃/⌥ спершу відпустити.
        if language.matches(keyCode: code, mods: mods) {
            if isRepeat { return [] }
            return setMods([.win]) + [.press(.space), .release(.space)] + setMods([])
        }
        if macKeys {
            if mods == .command, code == 4 { return isRepeat ? [] : [.mac(.hide)] }       // ⌘H
            if mods == .command, code == 46 { return isRepeat ? [] : [.mac(.minimize)] }  // ⌘M
            if let sequence = Self.sequence(code, mods) {
                // ⌘⌫ повторюється, як на Mac; Alt+F4, Win+L та інші — один раз на натискання.
                if isRepeat, !sequence.repeats { return [] }
                out += setMods([])
                // Клавіша з послідовності вже натиснута (тримали ⌫, потім додали ⌘) — спершу відпустити.
                for (code, item) in held where sequence.strokes.contains(where: { $0.key == item.key }) {
                    held[code] = nil
                    out.append(.release(item.key))
                }
                for stroke in sequence.strokes { out += setMods(stroke.mods) + [.press(stroke.key), .release(stroke.key)] }
                return out + setMods([])
            }
        }
        // Утриману клавішу повторює сам ПК.
        guard !isRepeat, held[code] == nil, let plain = KeyMap.pcKey(code) else { return out }
        let (key, wanted) = macKeys ? Self.translate(code, plain, mods) : (plain, Self.rawMods(mods))
        out += setMods(side(wanted))
        // Та сама клавіша ПК уже натиснута іншою клавішею Mac — не дублювати.
        // ⌥Tab: один крок перемикача на натискання; утриманий Tab ПК повторював би сам.
        if held.values.contains(where: { $0.key == key }) { return out }
        if macKeys, code == 48, mods.contains(.option) { return out + [.press(key), .release(key)] }
        held[code] = Held(key: key, underCommand: mods.contains(.command))
        return out + [.press(key)]
    }

    public mutating func keyUp(_ code: UInt16) -> [Output] {
        guard let item = held.removeValue(forKey: code) else { return [] }
        return [.release(item.key)]
    }

    /// Зміна модифікатора; `mods` — стан після неї. `keys` — лічильник натискань клавіш у всій системі
    /// (`CGEventSource.counterForEventType`): клавішу між натисканням і відпусканням ⌘ могла забрати macOS чи Mac Utils
    /// (⌘Tab, глобальні сполучення) — тоді це не одиночне натискання і «Пуск» не відкривається.
    public mutating func flagsChanged(_ code: UInt16, mods: MacMods, time: Double = 0, keys: UInt64? = nil) -> [Output] {
        if code == KeyMap.capsLock { return [.press(.capsLock), .release(.capsLock)] }
        guard let family = Self.family(code) else { return [] }
        // Друга клавіша тієї ж пари ще натиснута: у `mods` родина лишається, тож дивимося на власний запис.
        let down = mods.contains(family) && !physical.contains(code)
        if down { physical.insert(code) } else { physical.remove(code) }
        reconcile(with: mods)
        var out: [Output] = []

        if down {
            // Одиночним вважається лише ⌘ чи ⌥ без інших модифікаторів і клавіш.
            // Клавіші, які вже тримали, теж можуть загубити відпускання, поки натиснуто ⌘.
            if family == .command { for code in held.keys { held[code]?.underCommand = true } }
            tap = macKeys && (family == .command || family == .option) && mods == family && held.isEmpty ? (code, keys) : nil
            altShift = macKeys && mods == [.option, .shift] && held.isEmpty
        }
        let pending = tap, chord = altShift && !down && (family == .option || family == .shift)
        if !down { tap = nil; altShift = false }

        if !mods.contains(.command), family == .command {
            // Відпускання клавіш, поки натиснуто ⌘, macOS може не віддати — відпускаємо самі.
            for (code, item) in held where item.underCommand {
                held[code] = nil
                out.append(.release(item.key))
            }
        }
        if !down, let pending, pending.code == code, mods.isEmpty, pending.keys == nil || pending.keys == keys {
            let key: PCKey = family == .command ? .win : .alt
            return out + setMods([]) + [.press(key), .release(key)]
        }
        // ⌥⇧: Alt натискається лише тепер, коли ясно, що між ними клавіші не було (⌥⇧← — виділення, не мова).
        if chord, !pcMods.contains(.alt) { out += setMods(pcMods.union([.shift, .alt])) }
        // ⇧ і ⌃ — одразу (виділення мишею, Ctrl+клік); ⌘ і ⌥ чекають на клавішу. Без «клавіатури Mac» — усе одразу.
        out += setMods(side(macKeys ? settled(mods) : Self.rawMods(mods)))
        return out
    }

    /// Перед натисканням кнопки миші чи прокруткою: ⌘-клік → Ctrl+клік, ⌥-клік → Alt+клік.
    public mutating func pointer(mods: MacMods) -> [Output] {
        tap = nil
        altShift = false
        reconcile(with: mods)
        var wanted = Self.rawMods(mods)
        if macKeys, wanted.remove(.win) != nil { wanted.insert(.control) }
        return setMods(side(wanted))
    }

    /// Відпустити на ПК усе. Викликати при втраті фокуса, перед відключенням і після відновлення зв’язку.
    public mutating func releaseAll() -> [Output] {
        let out = held.values.map(\.key).sorted { $0.vk < $1.vk }.map(Output.release)
        held = [:]
        physical = []
        tap = nil
        altShift = false
        return out + setMods([])
    }

    /// Курсор у macOS (Mission Control), і відпускання клавіш могли піти не до нас: відпустити на ПК те, чого фізично вже
    /// не тримають. Модифікатори — лише коли не тримають жодного: інакше їх вирівняє наступна подія.
    public mutating func releaseLifted(isDown: (UInt16) -> Bool, mods: MacMods) -> [Output] {
        var out: [Output] = []
        for (code, item) in held.sorted(by: { $0.key < $1.key }) where !isDown(code) {
            held[code] = nil
            out.append(.release(item.key))
        }
        reconcile(with: mods)
        if mods.isEmpty {
            tap = nil
            altShift = false
            out += setMods([])
        }
        return out
    }

    // MARK: Внутрішнє

    /// Модифікатор міг бути відпущений, поки вікно не бачило подій.
    private mutating func reconcile(with mods: MacMods) {
        physical = physical.filter { Self.family($0).map(mods.contains) ?? false }
    }

    /// Що тримати на ПК, коли змінився модифікатор: ⇧ і ⌃ як є; Ctrl/Win/Alt від ⌘ чи ⌥ — поки ті натиснуті.
    private func settled(_ mods: MacMods) -> Set<PCKey> {
        var wanted: Set<PCKey> = []
        if mods.contains(.shift) { wanted.insert(.shift) }
        if mods.contains(.control) { wanted.insert(.control) }
        if mods.contains(.command) { wanted.formUnion(pcMods.intersection([.control, .win])) }
        if mods.contains(.option) { wanted.formUnion(pcMods.intersection([.alt, .rightAlt]).map { _ in PCKey.alt }) }
        return wanted
    }

    /// Права клавіша на Mac — права й на ПК (правий Alt — AltGr).
    private func side(_ wanted: Set<PCKey>) -> Set<PCKey> {
        func only(_ right: UInt16, _ left: UInt16) -> Bool { physical.contains(right) && !physical.contains(left) }
        return Set(wanted.map { key in
            switch key {
            case .shift where only(KeyMap.rightShift, KeyMap.leftShift): .rightShift
            case .alt where only(KeyMap.rightOption, KeyMap.leftOption): .rightAlt
            default: key
            }
        })
    }

    private mutating func setMods(_ wanted: Set<PCKey>) -> [Output] {
        let up = pcMods.subtracting(wanted).sorted { $0.vk < $1.vk }, down = wanted.subtracting(pcMods).sorted { $0.vk < $1.vk }
        pcMods = wanted
        // Спершу відпустити, тоді натиснути: Ctrl і Shift, натиснуті разом навіть на мить, перемикають мову в Windows.
        return up.map(Output.release) + down.map(Output.press)
    }

    private static func family(_ code: UInt16) -> MacMods? {
        switch code {
        case KeyMap.leftCommand, KeyMap.rightCommand: .command
        case KeyMap.leftShift, KeyMap.rightShift: .shift
        case KeyMap.leftOption, KeyMap.rightOption: .option
        case KeyMap.leftControl, KeyMap.rightControl: .control
        default: nil
        }
    }

    private static func rawMods(_ mods: MacMods) -> Set<PCKey> {
        var out: Set<PCKey> = []
        if mods.contains(.command) { out.insert(.win) }
        if mods.contains(.shift) { out.insert(.shift) }
        if mods.contains(.control) { out.insert(.control) }
        if mods.contains(.option) { out.insert(.alt) }
        return out
    }

    // MARK: Таблиця

    struct Sequence { let strokes: [(key: PCKey, mods: Set<PCKey>)]; var repeats = false }

    /// Сполучення, що стають окремою послідовністю на ПК.
    static func sequence(_ code: UInt16, _ mods: MacMods) -> Sequence? {
        switch (code, mods) {
        case (51, .command): Sequence(strokes: [(.home, [.shift]), (.backspace, [])], repeats: true)  // ⌘⌫
        case (12, .command): Sequence(strokes: [(.f4, [.alt])])                                       // ⌘Q → Alt+F4
        case (12, [.command, .control]): Sequence(strokes: [(.letter("L"), [.win])])                  // ⌃⌘Q → Win+L
        case (15, [.command, .option]): Sequence(strokes: [(.letter("R"), [.win])])                   // ⌥⌘R → Win+R
        case (2, [.command, .option]): Sequence(strokes: [(.letter("D"), [.win])])                    // ⌥⌘D → Win+D
        default: nil
        }
    }

    /// Клавіші, з якими ⌘ стає Ctrl: C V X Z A S F P N T W R L B I U K / D O − 0.
    private static let commandIsControl: Set<UInt16> = [8, 9, 7, 6, 0, 1, 3, 35, 45, 17, 13, 15, 37, 11, 34, 32, 40, 44, 2, 31, 27, 29]

    static func translate(_ code: UInt16, _ plain: PCKey, _ mods: MacMods) -> (PCKey, Set<PCKey>) {
        let shift: Set<PCKey> = mods.contains(.shift) ? [.shift] : []
        switch mods.subtracting(.shift) {
        case .command:
            switch code {
            case 123: return (.home, shift)
            case 124: return (.end, shift)
            case 126: return (.home, shift.union([.control]))
            case 125: return (.end, shift.union([.control]))
            case 24: return (plain, [.control])  // ⌘+ і ⇧⌘=
            case 6 where !shift.isEmpty: return (.letter("Y"), [.control])  // ⇧⌘Z
            case 17 where !shift.isEmpty: return (plain, [.control, .shift])  // ⇧⌘T
            case let c where shift.isEmpty && commandIsControl.contains(c): return (plain, [.control])
            default: break
            }
        case .option:
            if code == 123 || code == 124 { return (plain, shift.union([.control])) }  // по словах
            if code == 51, shift.isEmpty { return (plain, [.control]) }                // ⌥⌫
        default: break
        }
        return (plain, rawMods(mods))
    }
}
