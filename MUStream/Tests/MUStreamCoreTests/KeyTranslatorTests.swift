import XCTest
@testable import MUStreamCore

final class KeyTranslatorTests: XCTestCase {
    typealias Out = KeyTranslator.Output
    private var keys = KeyTranslator()
    private var pc: Set<PCKey> = []
    private var log: [String] = []
    private var clock = 0.0

    override func setUp() { keys = KeyTranslator(); pc = []; log = []; clock = 0 }

    /// «ПК»: стежить, що натиснуто, і не дає натиснути двічі чи відпустити ненатиснуте.
    private func pcGets(_ out: [Out], file: StaticString = #filePath, line: UInt = #line) {
        for item in out {
            switch item {
            case let .press(key):
                XCTAssertTrue(pc.insert(key).inserted, "двічі натиснуто \(key)", file: file, line: line)
                log.append("+" + name(key))
            case let .release(key):
                XCTAssertNotNil(pc.remove(key), "відпущено ненатиснуте \(key)", file: file, line: line)
                log.append("-" + name(key))
            case let .mac(action): log.append("mac:\(action)")
            }
        }
    }

    private func name(_ key: PCKey) -> String {
        let names: [PCKey: String] = [.control: "Ctrl", .shift: "Shift", .rightShift: "RShift", .alt: "Alt", .rightAlt: "RAlt", .win: "Win", .home: "Home", .end: "End",
                                      .backspace: "Back", .f4: "F4", .capsLock: "Caps", .space: "Space", PCKey(0x09): "Tab", PCKey(0x25, extended: true): "Left"]
        return names[key] ?? (key.vk >= 0x30 && key.vk <= 0x5A ? String(UnicodeScalar(key.vk)) : key.description)
    }

    private static let mods: [(MacMods, UInt16)] = [(.control, 59), (.option, 58), (.shift, 56), (.command, 55)]

    /// Повне натискання сполучення, як на клавіатурі; повертає, що побачив ПК.
    private func chord(_ code: UInt16, _ mods: MacMods, repeats: Int = 0, file: StaticString = #filePath, line: UInt = #line) -> String {
        log = []
        var held: MacMods = []
        for (mod, key) in Self.mods where mods.contains(mod) { held.insert(mod); pcGets(flags(key, held), file: file, line: line) }
        pcGets(keys.keyDown(code, mods: held), file: file, line: line)
        for _ in 0..<repeats { pcGets(keys.keyDown(code, mods: held, isRepeat: true), file: file, line: line) }
        pcGets(keys.keyUp(code), file: file, line: line)
        for (mod, key) in Self.mods.reversed() where mods.contains(mod) { held.remove(mod); pcGets(flags(key, held), file: file, line: line) }
        XCTAssertTrue(pc.isEmpty, "залишилося натиснутим: \(pc)", file: file, line: line)
        XCTAssertTrue(keys.isIdle, file: file, line: line)
        return log.joined(separator: " ")
    }

    private func flags(_ code: UInt16, _ mods: MacMods) -> [Out] { clock += 0.05; return keys.flagsChanged(code, mods: mods, time: clock) }

    func testApprovedTable() {
        XCTAssertEqual(chord(8, .command), "+Ctrl +C -C -Ctrl")
        XCTAssertEqual(chord(9, .command), "+Ctrl +V -V -Ctrl")
        XCTAssertEqual(chord(6, [.command, .shift]), "+Shift -Shift +Ctrl +Y -Y -Ctrl +Shift -Shift")
        XCTAssertEqual(chord(17, [.command, .shift]), "+Shift +Ctrl +T -T -Ctrl -Shift")
        XCTAssertEqual(chord(24, .command), "+Ctrl +VK_BB -VK_BB -Ctrl")
        XCTAssertEqual(chord(123, .command), "+Home -Home")
        XCTAssertEqual(chord(124, [.command, .shift]), "+Shift +End -End -Shift")
        XCTAssertEqual(chord(126, .command), "+Ctrl +Home -Home -Ctrl")
        XCTAssertEqual(chord(123, .option), "+Ctrl +Left -Left -Ctrl")
        XCTAssertEqual(chord(51, .option), "+Ctrl +Back -Back -Ctrl")
        XCTAssertEqual(chord(51, .command), "+Shift +Home -Home -Shift +Back -Back")
        XCTAssertEqual(chord(12, .command), "+Alt +F4 -F4 -Alt")
        XCTAssertEqual(chord(48, .option), "+Alt +Tab -Tab -Alt")
        XCTAssertEqual(chord(14, .command), "+Win +E -E -Win", "поза таблицею ⌘ — це Win")
    }

    /// Жодне сполучення з ⌘ чи ⌥ не показує ПК «голу» Win чи Alt: інакше відкривається «Пуск» або меню програми.
    func testNoBareWinOrAltForAnyChord() {
        let all: [MacMods] = [.command, .option, [.command, .shift], [.option, .shift], [.command, .option], [.command, .control], [.control, .option], [.command, .option, .shift, .control]]
        for mods in all {
            for code in UInt16(0)...126 where KeyMap.pcKey(code) != nil {
                let seen = chord(code, mods)
                XCTAssertFalse(seen.contains("+Win -Win") || seen.contains("+Alt -Alt"), "\(code) \(mods): \(seen)")
                if !mods.contains(.control) { XCTAssertFalse(switchesLanguage(seen), "\(code) \(mods): \(seen)") }
            }
        }
    }

    /// Ctrl+Shift або Alt+Shift, натиснуті й відпущені без іншої клавіші, у Windows перемикають мову.
    private func switchesLanguage(_ seen: String) -> Bool {
        var down: Set<String> = [], armed = false
        for item in seen.split(separator: " ") {
            let key = String(item.dropFirst())
            if item.hasPrefix("+") {
                down.insert(key)
                armed = down.isSuperset(of: ["Ctrl", "Shift"]) || down.isSuperset(of: ["Alt", "Shift"]) ? ["Ctrl", "Alt", "Shift"].contains(key) : false
            } else {
                if armed { return true }
                down.remove(key)
            }
        }
        return false
    }

    func testLockUsesWinL() {
        let seen = chord(12, [.command, .control])
        XCTAssertTrue(seen.contains("+Win"), seen)
        XCTAssertTrue(seen.contains("+L -L"), seen)
        XCTAssertFalse(seen.contains("F4"), seen)
        // Під час L натиснуто лише Win.
        let before = seen.components(separatedBy: "+L")[0]
        XCTAssertTrue(before.contains("-Ctrl"), seen)
    }

    func testSingleCommandTapOpensStart() {
        pcGets(flags(55, .command))
        XCTAssertEqual(log, [])
        pcGets(flags(55, []))
        XCTAssertEqual(log, ["+Win", "-Win"])
    }

    /// Як у Moonlight з Mac Utils: «Пуск» — за будь-якої тривалості, якщо між ними нічого не натиснуто.
    func testLongCommandHoldStillOpensStart() {
        pcGets(keys.flagsChanged(55, mods: .command, time: 10, keys: 7))
        pcGets(keys.flagsChanged(55, mods: [], time: 12, keys: 7))
        XCTAssertEqual(log, ["+Win", "-Win"])
    }

    /// ⌘Tab (перемикач Mac Utils чи macOS) і глобальні сполучення Mac Utils забирають клавішу — вікно бачить лише ⌘.
    func testCommandWithAKeyTakenBySystemIsNotATap() {
        pcGets(keys.flagsChanged(55, mods: .command, time: 0, keys: 7))
        pcGets(keys.flagsChanged(55, mods: [], time: 0.2, keys: 8))
        pcGets(keys.flagsChanged(58, mods: .option, time: 1, keys: 8))
        pcGets(keys.flagsChanged(58, mods: [], time: 1.1, keys: 9))
        XCTAssertEqual(log, [], "ні «Пуск», ні Alt")
    }

    func testCombinedModifierHoldIsNotATap() {
        // ⌃⌥P забирає Mac Utils: P вікно не бачить, зайвий Alt на ПК не йде.
        pcGets(flags(59, .control)); pcGets(flags(58, [.control, .option])); pcGets(flags(58, .control)); pcGets(flags(59, []))
        XCTAssertEqual(log, ["+Ctrl", "-Ctrl"])
    }

    /// ⌥⇧ — перемикання розкладки Windows (Alt+Shift), у якому б порядку не натискали й не відпускали.
    func testOptionShiftSwitchesWindowsLayout() {
        pcGets(flags(58, .option)); pcGets(flags(56, [.option, .shift]))
        XCTAssertEqual(log, ["+Shift"], "Alt — ще ні: могла бути ⌥⇧←")
        pcGets(flags(58, .shift)); pcGets(flags(56, []))
        XCTAssertEqual(log, ["+Shift", "+Alt", "-Alt", "-Shift"])
        log = []
        pcGets(flags(56, .shift)); pcGets(flags(58, [.option, .shift])); pcGets(flags(56, .option)); pcGets(flags(58, []))
        XCTAssertEqual(log, ["+Shift", "+Alt", "-Shift", "-Alt"])
        XCTAssertTrue(pc.isEmpty)
        XCTAssertTrue(keys.isIdle)
    }

    /// ⌥⇧← — без Alt: це виділення, а не мова.
    func testOptionShiftWithAKeyIsNotALayoutSwitch() {
        XCTAssertFalse(chord(123, [.option, .shift]).contains("Alt"))
        log = []
        pcGets(flags(58, .option)); pcGets(flags(56, [.option, .shift])); pcGets(flags(59, [.option, .shift, .control]))
        pcGets(flags(59, [.option, .shift])); pcGets(flags(56, .option)); pcGets(flags(58, []))
        XCTAssertFalse(log.contains("+Alt"), "⌃⌥⇧ — сполучення MU Stream, не мова: \(log)")
    }

    /// Сполучення мови Mac (⌃Space, ⌃⌥Space) — Win+Space на ПК, раз на натискання; утримувані модифікатори спершу відпущено.
    func testLanguageShortcutBecomesWinSpace() {
        keys.language = .standard
        XCTAssertEqual(chord(49, .control, repeats: 3), "+Ctrl -Ctrl +Win +Space -Space -Win")
        // ⌥ відпустили раніше за ⌃: утримуваний ⌃ знову стає Ctrl — як після будь-якого сполучення з ⌃⌥.
        XCTAssertEqual(chord(49, [.control, .option]), "+Ctrl -Ctrl +Win +Space -Space -Win +Ctrl -Ctrl")
        keys.language = InputSourceKeys(shortcuts: [])
        XCTAssertEqual(chord(49, .control), "+Ctrl +Space -Space -Ctrl", "не перехоплюємо — звичайне Ctrl+Space")
    }

    func testInputSourceShortcutsFromSettings() {
        XCTAssertEqual(InputSourceKeys.parse(nil), .standard)
        let saved: [String: Any] = [
            "60": ["enabled": 1, "value": ["parameters": [32, 49, 262_144], "type": "standard"]],
            "61": ["enabled": 0, "value": ["parameters": [32, 49, 786_432], "type": "standard"]],
        ]
        XCTAssertEqual(InputSourceKeys.parse(saved).shortcuts, [.init(id: 60, keyCode: 49, mods: .control)])
        let custom: [String: Any] = ["60": ["enabled": true, "value": ["parameters": [65535, 50, 1_572_864]]]]
        let keys = InputSourceKeys.parse(custom)
        XCTAssertEqual(keys.shortcuts.first, .init(id: 60, keyCode: 50, mods: [.option, .command]))
        XCTAssertTrue(keys.shortcuts.contains { $0.id == 61 }, "61 немає в налаштуваннях — типове")
        XCTAssertTrue(keys.matches(keyCode: 50, mods: [.option, .command]))
        XCTAssertFalse(keys.matches(keyCode: 50, mods: .command))
        XCTAssertEqual(InputSourceKeys.parse(["60": ["enabled": true]]).shortcuts.map(\.id), [61], "без клавіші — пропуск")
    }

    /// ⌘Tab: вікно втрачає фокус, далі подій немає.
    func testFocusLossReleasesEverythingWithoutStart() {
        pcGets(flags(56, .shift)); pcGets(keys.keyDown(0, mods: .shift)); pcGets(flags(55, [.shift, .command]))
        pcGets(keys.releaseAll())
        XCTAssertTrue(pc.isEmpty)
        XCTAssertFalse(log.contains("+Win"))
        // Запізніле відпускання після повернення — ніщо.
        pcGets(keys.keyUp(0)); pcGets(flags(55, []))
        XCTAssertTrue(pc.isEmpty)
        XCTAssertFalse(log.contains("+Win"))
    }

    /// macOS не віддає keyUp клавіші, натиснутої з ⌘: вона не має залипнути.
    func testMissingKeyUpUnderCommandIsReleasedWithCommand() {
        pcGets(flags(55, .command)); pcGets(keys.keyDown(6, mods: .command))
        XCTAssertTrue(pc.contains(.letter("Z")))
        pcGets(flags(55, []))
        XCTAssertTrue(pc.isEmpty)
    }

    /// Відпускання ⌘ теж загубилося: наступна звичайна клавіша йде без Ctrl.
    func testLostModifierReleaseDoesNotLeak() {
        pcGets(flags(55, .command)); pcGets(keys.keyDown(8, mods: .command)); pcGets(keys.keyUp(8))
        log = []
        pcGets(keys.keyDown(0, mods: []))
        XCTAssertEqual(log, ["-Ctrl", "+A"])
    }

    func testRepeats() {
        XCTAssertEqual(chord(6, .command, repeats: 5), "+Ctrl +Z -Z -Ctrl", "повторює ПК")
        XCTAssertEqual(chord(12, .command, repeats: 5), "+Alt +F4 -F4 -Alt", "⌘Q — одне вікно")
        XCTAssertEqual(chord(51, .command, repeats: 1).components(separatedBy: "+Back").count, 3)
        XCTAssertEqual(chord(48, .option, repeats: 5), "+Alt +Tab -Tab -Alt")
    }

    /// Тримали ⌫, потім додали ⌘: на ПК Backspace не натискається вдруге поверх натиснутого.
    func testSequenceWhileItsKeyIsHeld() {
        pcGets(keys.keyDown(51, mods: [])); pcGets(flags(55, .command)); pcGets(keys.keyDown(51, mods: .command))
        XCTAssertEqual(log, ["+Back", "-Back", "+Shift", "+Home", "-Home", "-Shift", "+Back", "-Back"])
        pcGets(keys.keyUp(51)); pcGets(flags(55, []))
        XCTAssertTrue(pc.isEmpty)
    }

    /// Тримали A, натиснули ⌘, A відпустили (macOS про це не сказала), відпустили ⌘ — на ПК A не залипає.
    func testKeyHeldBeforeCommandIsReleasedWithIt() {
        pcGets(keys.keyDown(0, mods: [])); pcGets(flags(55, .command)); pcGets(flags(55, []))
        XCTAssertTrue(pc.isEmpty)
        pcGets(keys.keyUp(0))
        XCTAssertEqual(log, ["+A", "-A"])
    }

    func testStaysOnMac() {
        XCTAssertEqual(chord(4, .command), "mac:hide")
        XCTAssertEqual(chord(46, .command, repeats: 3), "mac:minimize")
    }

    func testPointerTurnsCommandIntoControl() {
        pcGets(flags(55, .command)); pcGets(keys.pointer(mods: .command))
        XCTAssertEqual(pc, [.control])
        pcGets(flags(55, []))
        XCTAssertTrue(pc.isEmpty)
        XCTAssertFalse(log.contains("+Win"))
    }

    func testWithoutMacKeysEverythingIsRaw() {
        keys.macKeys = false
        XCTAssertEqual(chord(8, .command), "+Win +C -C -Win")
        XCTAssertEqual(chord(4, .command), "+Win +H -H -Win")
        log = []
        pcGets(flags(55, .command)); pcGets(flags(55, []))
        XCTAssertEqual(log, ["+Win", "-Win"])
    }

    func testRightModifiersAndCaps() {
        pcGets(flags(61, .option)); pcGets(keys.keyDown(14, mods: .option))
        XCTAssertEqual(pc, [.rightAlt, .letter("E")])
        pcGets(keys.releaseAll())
        pcGets(flags(57, [])); pcGets(flags(57, []))
        XCTAssertEqual(log.suffix(4), ["+Caps", "-Caps", "+Caps", "-Caps"])
        pcGets(flags(60, .shift))
        XCTAssertEqual(pc, [.rightShift])
        pcGets(flags(60, []))
        XCTAssertTrue(pc.isEmpty)
    }

    /// Випадковий набір подій, зокрема загублених: після releaseAll на ПК нічого не натиснуто.
    func testRandomEventsNeverStick() {
        var random = SystemRandomNumberGenerator()
        let modKeys: [(UInt16, MacMods)] = [(55, .command), (54, .command), (56, .shift), (60, .shift), (58, .option), (61, .option), (59, .control), (62, .control)]
        for _ in 0..<300 {
            keys = KeyTranslator(macKeys: Bool.random(using: &random)); pc = []
            var mods: MacMods = []
            for _ in 0..<80 {
                let code = [0, 8, 12, 48, 51, 123, 15, 4].randomElement(using: &random)! as UInt16
                switch Int.random(in: 0..<10, using: &random) {
                case 0...3: pcGets(keys.keyDown(code, mods: mods, isRepeat: Bool.random(using: &random)))
                case 4...6: pcGets(keys.keyUp(code))
                case 7, 8:
                    let (key, family) = modKeys.randomElement(using: &random)!
                    mods.formSymmetricDifference(family)
                    pcGets(flags(key, mods))
                default: pcGets(keys.pointer(mods: mods))
                }
            }
            pcGets(keys.releaseAll())
            XCTAssertTrue(pc.isEmpty && keys.isIdle)
        }
    }

    /// Людина натискає й відпускає клавіші як завгодно; відпустила всі — на ПК нічого не тримається і без releaseAll.
    /// Відпускання клавіш, поки натиснуто ⌘, macOS може не віддати.
    func testNothingIsHeldOnceAllKeysAreUp() {
        var random = SystemRandomNumberGenerator()
        let families: [UInt16: MacMods] = [55: .command, 54: .command, 56: .shift, 60: .shift, 58: .option, 61: .option, 59: .control, 62: .control]
        let codes: [UInt16] = [0, 8, 12, 48, 51, 123, 15, 4, 18] + families.keys
        for macKeys in [true, false] {
            for _ in 0..<300 {
                keys = KeyTranslator(macKeys: macKeys); pc = []; log = []
                var down: Set<UInt16> = [], history: [String] = []
                func mods() -> MacMods { down.reduce(into: []) { if let f = families[$1] { $0.insert(f) } } }
                func toggle(_ code: UInt16) {
                    let press = down.insert(code).inserted
                    if !press { down.remove(code) }
                    history.append((press ? "+" : "-") + "\(code)")
                    if families[code] != nil { pcGets(flags(code, mods())) }
                    else if press { pcGets(keys.keyDown(code, mods: mods())) }
                    else if !(macKeys && mods().contains(.command) && Bool.random(using: &random)) { pcGets(keys.keyUp(code)) }
                }
                for _ in 0..<40 { toggle(codes.randomElement(using: &random)!) }
                while let code = down.randomElement(using: &random) { toggle(code) }
                XCTAssertTrue(pc.isEmpty, "\(pc) після \(history.joined(separator: " "))")
            }
        }
    }

    func testKeyMap() {
        let letters = (UInt16(0)...126).compactMap(KeyMap.pcKey).filter { (0x41...0x5A).contains($0.vk) }
        XCTAssertEqual(Set(letters).count, 26)
        XCTAssertEqual(KeyMap.pcKey(123), PCKey(0x25, extended: true))
        XCTAssertEqual(KeyMap.pcKey(76), PCKey(0x0D, extended: true))
        XCTAssertEqual(KeyMap.pcKey(36), PCKey(0x0D))
        XCTAssertNil(KeyMap.pcKey(63), "fn лишається на Mac")
    }
}
