import CoreGraphics
@testable import MUMoonlightKeys
import XCTest

/// Таблица «вход → выход» (`.audit/keys-moonlight-approved.md`) и прототип.
final class MoonlightKeysTests: XCTestCase {
    let cmd = KeyMods.command.flags
    let cmdShift = KeyMods([.command, .shift]).flags
    let cmdCtrl = KeyMods([.command, .control]).flags
    let opt = KeyMods.option.flags

    private func down(_ code: Int64, _ flags: UInt64) -> KeyStroke { KeyStroke(.down, code, flags) }
    private func up(_ code: Int64, _ flags: UInt64) -> KeyStroke { KeyStroke(.up, code, flags) }
    private let cmdDown = KeyStroke(.flags, MoonlightKeys.keyLeftCommand, KeyMods.command.flags)
    private let cmdUp = KeyStroke(.flags, MoonlightKeys.keyLeftCommand, 0)

    /// ⌘ нажата, клавиша, клавиша отпущена, ⌘ отпущена — что уходит в Moonlight.
    private func chord(_ code: Int64, _ flags: UInt64, machine: inout MoonlightKeysMachine) -> [MoonlightKeyAction] {
        [machine.process(cmdDown, front: true, synthetic: false),
         machine.process(down(code, flags), front: true, synthetic: false),
         machine.process(up(code, flags), front: true, synthetic: false),
         machine.process(cmdUp, front: true, synthetic: false)]
    }

    func testCommandCBecomesControlCWithoutWinOnPC() {
        var machine = MoonlightKeysMachine()
        let actions = chord(KeyCode.c, cmd, machine: &machine)
        XCTAssertEqual(actions[0], .replace([]), "⌘ придержана: Win на ПК не нажимается")
        XCTAssertEqual(actions[1], .modify(KeyStroke(.down, KeyCode.c, KeyMods.control.flags)))
        XCTAssertEqual(actions[2], .modify(KeyStroke(.up, KeyCode.c, KeyMods.control.flags)))
        XCTAssertEqual(actions[3], .replace([]), "⌘ отпущена после замены — ни Win, ни «Пуска»")
    }

    func testWholeCommandTable() {
        let ctrl: [(Int64, String)] = [(KeyCode.c, "copy"), (KeyCode.v, "paste"), (KeyCode.x, "cut"), (KeyCode.z, "undo"),
                                       (KeyCode.a, "selectAll"), (KeyCode.s, "save"), (KeyCode.f, "find"), (KeyCode.p, "print"),
                                       (KeyCode.n, "new"), (KeyCode.t, "newTab"), (KeyCode.w, "close"), (KeyCode.r, "reload"),
                                       (KeyCode.l, "address"), (KeyCode.b, "bold"), (KeyCode.i, "italic"), (KeyCode.u, "underline"),
                                       (KeyCode.k, "link"), (KeyCode.slash, "comment"), (KeyCode.d, "bookmark"), (KeyCode.o, "open"),
                                       (KeyCode.equal, "zoomIn"), (KeyCode.minus, "zoomOut"), (KeyCode.zero, "zoomReset")]
        for (code, id) in ctrl {
            let shortcut = MoonlightShortcut.match(keyCode: code, flags: cmd, enabled: MoonlightShortcut.defaultEnabled)
            XCTAssertEqual(shortcut?.id, id)
            XCTAssertEqual(shortcut?.translated(down(code, cmd)), KeyStroke(.down, code, KeyMods.control.flags), id)
        }
        let redo = MoonlightShortcut.match(keyCode: KeyCode.z, flags: cmdShift, enabled: MoonlightShortcut.defaultEnabled)
        XCTAssertEqual(redo?.translated(down(KeyCode.z, cmdShift)), KeyStroke(.down, KeyCode.y, KeyMods.control.flags), "⇧⌘Z → Ctrl+Y")
        let reopen = MoonlightShortcut.match(keyCode: KeyCode.t, flags: cmdShift, enabled: MoonlightShortcut.defaultEnabled)
        XCTAssertEqual(reopen?.translated(down(KeyCode.t, cmdShift)), KeyStroke(.down, KeyCode.t, KeyMods([.control, .shift]).flags))
        let plus = MoonlightShortcut.match(keyCode: KeyCode.equal, flags: cmdShift, enabled: MoonlightShortcut.defaultEnabled)
        XCTAssertEqual(plus?.id, "zoomIn", "⌘+ набирают и с ⇧")
    }

    func testTextAndSelection() {
        let enabled = MoonlightShortcut.defaultEnabled
        func out(_ code: Int64, _ flags: UInt64) -> KeyStroke? {
            MoonlightShortcut.match(keyCode: code, flags: flags, enabled: enabled)?.translated(down(code, flags))
        }
        XCTAssertEqual(out(KeyCode.left, cmd), KeyStroke(.down, KeyCode.home, 0))
        XCTAssertEqual(out(KeyCode.right, cmdShift), KeyStroke(.down, KeyCode.end, KeyMods.shift.flags), "⇧⌘→ → Shift+End")
        XCTAssertEqual(out(KeyCode.up, cmd), KeyStroke(.down, KeyCode.home, KeyMods.control.flags))
        XCTAssertEqual(out(KeyCode.down, cmdShift), KeyStroke(.down, KeyCode.end, KeyMods([.control, .shift]).flags))
        XCTAssertEqual(out(KeyCode.left, opt), KeyStroke(.down, KeyCode.left, KeyMods.control.flags), "⌥← → Ctrl+←")
        XCTAssertEqual(out(KeyCode.right, KeyMods([.option, .shift]).flags), KeyStroke(.down, KeyCode.right, KeyMods([.control, .shift]).flags))
        XCTAssertEqual(out(KeyCode.backspace, opt), KeyStroke(.down, KeyCode.backspace, KeyMods.control.flags), "⌥⌫ → Ctrl+Backspace")
        // Биты Fn и цифрового блока у стрелок сохраняются.
        let arrowBits: UInt64 = 0x80_0000 | 0x20_0000
        XCTAssertEqual(out(KeyCode.left, cmd | arrowBits)?.flags, arrowBits)
    }

    func testOptionShortcutsDoNotNeedCommand() {
        var machine = MoonlightKeysMachine()
        XCTAssertEqual(machine.process(down(KeyCode.left, opt), front: true, synthetic: false),
                       .modify(KeyStroke(.down, KeyCode.left, KeyMods.control.flags)))
        XCTAssertEqual(machine.process(up(KeyCode.left, opt), front: true, synthetic: false),
                       .modify(KeyStroke(.up, KeyCode.left, KeyMods.control.flags)))
    }

    func testDeleteToLineStartIsTwoPresses() {
        var machine = MoonlightKeysMachine()
        let actions = chord(KeyCode.backspace, cmd, machine: &machine)
        XCTAssertEqual(actions[1], .replace([KeyStroke(.down, KeyCode.home, KeyMods.shift.flags), KeyStroke(.up, KeyCode.home, KeyMods.shift.flags),
                                             KeyStroke(.down, KeyCode.backspace, 0), KeyStroke(.up, KeyCode.backspace, 0)]))
        XCTAssertEqual(actions[2], .replace([]), "отпускание ⌫ — поглощено, всё уже отправлено")
        XCTAssertEqual(actions[3], .replace([]))
    }

    func testSystemCombos() {
        var machine = MoonlightKeysMachine()
        XCTAssertEqual(chord(KeyCode.q, cmd, machine: &machine)[1], .replace([]), "⌘Q не закрывает Moonlight")
        var lock = MoonlightKeysMachine()
        XCTAssertEqual(chord(KeyCode.q, cmdCtrl, machine: &lock)[1], .replace(MoonlightShortcut.winL), "⌃⌘Q → Win+L")
        XCTAssertEqual(MoonlightShortcut.winL.first, KeyStroke(.flags, KeyCode.leftControl, 0), "Ctrl на ПК сначала отпустить")
        XCTAssertFalse(MoonlightShortcut.defaultEnabled.contains("snip"), "⇧⌘4 по умолчанию выключено (снимок Mac), в прототипе — включено")
        var snip = MoonlightKeysMachine(enabled: MoonlightShortcut.defaultEnabled.union(["snip"]))
        XCTAssertEqual(chord(KeyCode.four, cmdShift, machine: &snip)[1], .replace(MoonlightShortcut.winShiftS))
    }

    func testCommandAloneIsWinAndOthersAreWinPlusKey() {
        var machine = MoonlightKeysMachine()
        XCTAssertEqual(machine.process(cmdDown, front: true, synthetic: false), .replace([]))
        XCTAssertEqual(machine.process(cmdUp, front: true, synthetic: false), .replace([cmdDown, cmdUp]), "⌘ отдельно → Win")
        var other = MoonlightKeysMachine()
        _ = other.process(cmdDown, front: true, synthetic: false)
        XCTAssertEqual(other.process(down(KeyCode.h + 100, cmd), front: true, synthetic: false),
                       .replace([cmdDown, down(KeyCode.h + 100, cmd)]), "⌘ + клавиша вне таблицы → Win+клавиша")
        XCTAssertEqual(other.process(cmdUp, front: true, synthetic: false), .pass, "Win уже на ПК — отпускание как есть")
    }

    func testStayOnMacKeysDoNotPressWin() {
        for (code, flags) in [(KeyCode.tab, cmd), (KeyCode.space, cmd), (KeyCode.h, cmd), (KeyCode.m, cmd)] {
            var machine = MoonlightKeysMachine()
            let actions = chord(code, flags, machine: &machine)
            XCTAssertEqual(actions[1], .pass, "остаётся на Mac: \(code)")
            XCTAssertEqual(actions[3], .replace([]), "и Win на ПК не нажимается: \(code)")
        }
    }

    func testShiftWhileCommandHeldHidesCommandFromMoonlight() {
        var machine = MoonlightKeysMachine()
        _ = machine.process(cmdDown, front: true, synthetic: false)
        let shift = KeyStroke(.flags, 56, cmdShift)
        XCTAssertEqual(machine.process(shift, front: true, synthetic: false), .modify(KeyStroke(.flags, 56, KeyMods.shift.flags)))
    }

    func testOnlyWhenMoonlightIsFrontAndNotSynthetic() {
        var machine = MoonlightKeysMachine()
        XCTAssertEqual(machine.process(cmdDown, front: false, synthetic: false), .pass, "в программах Mac ничего не меняется")
        XCTAssertEqual(machine.process(down(KeyCode.c, cmd), front: false, synthetic: false), .pass)
        XCTAssertEqual(machine.process(down(KeyCode.c, cmd), front: true, synthetic: true), .pass, "свои события — без зацикливания")
    }

    func testEachShortcutCanBeDisabled() {
        var machine = MoonlightKeysMachine(enabled: MoonlightShortcut.defaultEnabled.subtracting(["copy"]))
        let actions = chord(KeyCode.c, cmd, machine: &machine)
        XCTAssertEqual(actions[1], .replace([cmdDown, down(KeyCode.c, cmd)]), "выключено — ⌘C идёт как есть (Win+C)")
        XCTAssertEqual(Set(MoonlightShortcut.all.map(\.id)).count, MoonlightShortcut.all.count, "идентификаторы уникальны")
    }

    func testKeyUpKeepsReplacementAfterCommandReleased() {
        var machine = MoonlightKeysMachine()
        _ = machine.process(cmdDown, front: true, synthetic: false)
        _ = machine.process(down(KeyCode.c, cmd), front: true, synthetic: false)
        XCTAssertEqual(machine.process(cmdUp, front: true, synthetic: false), .replace([]))
        XCTAssertEqual(machine.process(up(KeyCode.c, 0), front: true, synthetic: false), .modify(KeyStroke(.up, KeyCode.c, KeyMods.control.flags)))
    }

    func testPassModeDoesNotHideCommand() {
        var machine = MoonlightKeysMachine(commandMode: .pass)
        XCTAssertEqual(machine.process(cmdDown, front: true, synthetic: false), .pass)
        XCTAssertEqual(machine.process(down(KeyCode.c, cmd), front: true, synthetic: false),
                       .modify(KeyStroke(.down, KeyCode.c, KeyMods.control.flags)))
    }

    func testProbeOptions() {
        XCTAssertNil(MoonlightProbeOptions.parse(["--moonlight-keys-tap=hid"]))
        let base = MoonlightProbeOptions.parse(["--moonlight-keys-probe"])
        XCTAssertEqual(base?.level, .session)
        XCTAssertEqual(base?.commandMode, .hide)
        XCTAssertEqual(base?.route, .pid)
        let hid = MoonlightProbeOptions.parse(["--moonlight-keys-probe", "--moonlight-keys-tap=hid", "--moonlight-keys-cmd=pass",
                                               "--moonlight-keys-post=session"])
        XCTAssertEqual(hid?.level, .hid)
        XCTAssertEqual(hid?.commandMode, .pass)
        XCTAssertEqual(hid?.route, .session)
    }

    func testProbeLineHasOnlyCodes() {
        let line = MoonlightProbeOptions.line(tap: "session", stroke: down(KeyCode.c, cmd),
                                              action: .modify(KeyStroke(.down, KeyCode.c, KeyMods.control.flags)), mode: .fullScreen)
        XCTAssertEqual(line, "клавиши Moonlight: tap session увидел вниз 8 ⌘ — заменено → вниз 8 Ctrl; окно на весь экран")
    }

    func testWindowMode() {
        let screen = CGRect(x: 0, y: 0, width: 1710, height: 1112)
        XCTAssertEqual(MoonlightWindowMode.of(window: screen, screens: [screen]), .fullScreen)
        XCTAssertEqual(MoonlightWindowMode.of(window: CGRect(x: 100, y: 80, width: 1280, height: 800), screens: [screen]), .windowed)
        XCTAssertEqual(MoonlightWindowMode.of(window: nil, screens: [screen]), .none)
    }

    // MARK: Скриншот Mac Utils (дополнение 28.11)

    /// ⇧⌘X — снимок экрана Mac Utils по умолчанию (`HotKeyAction.screenshot`).
    let screenshot = MoonlightReservedKey(id: 2, keyCode: Int(KeyCode.x), carbonModifiers: 0x0100 | 0x0200)

    func testCarbonModifiersConversion() {
        XCTAssertEqual(screenshot.mods, [.command, .shift])
        XCTAssertEqual(MoonlightReservedKey(id: 3, keyCode: 7, carbonModifiers: 0x0100 | 0x0200 | 0x0800).mods, [.command, .shift, .option])
        XCTAssertEqual(MoonlightReservedKey(id: 9, keyCode: 35, carbonModifiers: 0x1000 | 0x0800).mods, [.control, .option])
    }

    func testScreenshotHotKeyIsNotReplacedAndDoesNotPressWin() {
        var machine = MoonlightKeysMachine()
        machine.reserved = [screenshot]
        let actions = chord(KeyCode.x, cmdShift, machine: &machine)
        XCTAssertEqual(actions[1], .pass, "сработает горячая клавиша Mac Utils, в Moonlight не уходит как Win+Shift+X")
        XCTAssertEqual(actions[2], .pass)
        XCTAssertEqual(actions[3], .replace([]), "и Win на ПК не нажимается")
    }

    func testReassignedScreenshotKeyWinsOverTable() {
        // Пользователь переназначил снимок на ⌘D (в таблице ⌘D → Ctrl+D): своя клавиша Mac Utils важнее замены.
        var machine = MoonlightKeysMachine()
        machine.reserved = [MoonlightReservedKey(id: 2, keyCode: Int(KeyCode.d), carbonModifiers: 0x0100)]
        XCTAssertEqual(chord(KeyCode.d, cmd, machine: &machine)[1], .pass)
    }

    func testCaptureModeSwallowsAndRunsAction() {
        var machine = MoonlightKeysMachine()
        machine.reserved = [screenshot]
        machine.reservedHandling = .capture
        let actions = chord(KeyCode.x, cmdShift, machine: &machine)
        XCTAssertEqual(actions[1], .hotKey(2), "ловим tap и вызываем снимок сами")
        XCTAssertEqual(actions[2], .replace([]), "отпускание тоже поглощаем")
        XCTAssertEqual(actions[3], .replace([]))
    }

    // MARK: Ревью #227

    func testLogSkipsPlainTyping() {
        XCTAssertFalse(MoonlightProbeOptions.shouldLog(down(KeyCode.c, 0), action: .pass), "буква — никогда (пароль)")
        XCTAssertFalse(MoonlightProbeOptions.shouldLog(down(KeyCode.c, KeyMods.shift.flags), action: .pass), "заглавная — тоже")
        XCTAssertFalse(MoonlightProbeOptions.shouldLog(down(KeyCode.c, 0), action: nil), "и у наблюдателя")
        XCTAssertTrue(MoonlightProbeOptions.shouldLog(down(KeyCode.c, cmd), action: .pass))
        XCTAssertTrue(MoonlightProbeOptions.shouldLog(down(KeyCode.left, opt), action: nil))
        XCTAssertTrue(MoonlightProbeOptions.shouldLog(cmdDown, action: .pass), "смена модификатора")
        XCTAssertTrue(MoonlightProbeOptions.shouldLog(up(KeyCode.c, 0), action: .modify(up(KeyCode.c, KeyMods.control.flags))),
                      "заменённое — пишем")
    }

    func testPressModeSendsRealControlPress() {
        var machine = MoonlightKeysMachine()
        machine.controlMode = .press
        let ctrl = KeyMods.control.flags
        let actions = chord(KeyCode.c, cmd, machine: &machine)
        XCTAssertEqual(actions[1], .replace([KeyStroke(.flags, KeyCode.leftControl, ctrl), KeyStroke(.down, KeyCode.c, ctrl)]),
                       "Ctrl нажимается настоящим flagsChanged до клавиши")
        XCTAssertEqual(actions[2], .replace([KeyStroke(.up, KeyCode.c, ctrl), KeyStroke(.flags, KeyCode.leftControl, 0)]),
                       "и отпускается после неё")
        XCTAssertEqual(actions[3], .replace([]))
        // Без Ctrl в замене (⌘← → Home) — как в режиме flags.
        var home = MoonlightKeysMachine()
        home.controlMode = .press
        XCTAssertEqual(chord(KeyCode.left, cmd, machine: &home)[1], .modify(KeyStroke(.down, KeyCode.home, 0)))
    }

    func testProbeControlFlag() {
        XCTAssertEqual(MoonlightProbeOptions.parse(["--moonlight-keys-probe"])?.control, .flags)
        XCTAssertEqual(MoonlightProbeOptions.parse(["--moonlight-keys-probe", "--moonlight-keys-ctrl=press"])?.control, .press)
    }
}
