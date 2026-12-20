import CoreGraphics
import MUCore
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
        XCTAssertEqual(chord(KeyCode.q, cmd, machine: &machine)[1], .replace(MoonlightShortcut.altF4), "⌘Q не закрывает Moonlight — Alt+F4 на ПК")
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
        for (code, flags) in [(KeyCode.space, cmd), (KeyCode.h, cmd), (KeyCode.m, cmd)] {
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
        XCTAssertEqual(base?.level, .hid, "полноэкранный стрим: HID — раньше любого tap сеанса")
        XCTAssertEqual(base?.commandMode, .hide)
        XCTAssertEqual(base?.route, .hid, "свои события — тем же путём, что с клавиатуры")
        XCTAssertEqual(base?.control, .press, "SDL берёт Ctrl из flagsChanged")
        let other = MoonlightProbeOptions.parse(["--moonlight-keys-probe", "--moonlight-keys-tap=session", "--moonlight-keys-cmd=pass",
                                                 "--moonlight-keys-post=pid", "--moonlight-keys-ctrl=flags"])
        XCTAssertEqual(other?.level, .session)
        XCTAssertEqual(other?.commandMode, .pass)
        XCTAssertEqual(other?.route, .pid)
        XCTAssertEqual(other?.control, .flags)
    }

    func testProbeLineHasOnlyCodes() {
        let line = MoonlightProbeOptions.line(tap: "hid", stroke: down(KeyCode.c, cmd),
                                              action: .modify(KeyStroke(.down, KeyCode.c, KeyMods.control.flags)), window: "на весь экран (окон 1, слои 0)")
        XCTAssertEqual(line, "клавиши Moonlight: tap hid увидел вниз 8 ⌘ — заменено → вниз 8 Ctrl; окно на весь экран (окон 1, слои 0)")
    }

    func testWindowMode() {
        let screen = CGRect(x: 0, y: 0, width: 1710, height: 1112)
        typealias W = MoonlightWindowMode.Window
        XCTAssertEqual(MoonlightWindowMode.of(frontmost: true, windows: [W(layer: 0, frame: screen)], screens: [screen]), .fullScreen)
        XCTAssertEqual(MoonlightWindowMode.of(frontmost: true, windows: [W(layer: 25, frame: screen)], screens: [screen]), .fullScreen,
                       "полноэкранное окно SDL на другом слое")
        XCTAssertEqual(MoonlightWindowMode.of(frontmost: true, windows: [], screens: [screen]), .fullScreen,
                       "впереди, а окна в списке нет (полноэкранный Space, 28.11) — на весь экран")
        XCTAssertEqual(MoonlightWindowMode.of(frontmost: false, windows: [], screens: [screen]), .none)
        XCTAssertEqual(MoonlightWindowMode.of(frontmost: true, windows: [W(layer: 0, frame: CGRect(x: 100, y: 80, width: 1280, height: 800))],
                                              screens: [screen]), .windowed)
        XCTAssertEqual(MoonlightWindowMode.of(frontmost: true, windows: [W(layer: 0, frame: CGRect(x: 0, y: 0, width: 10, height: 10))],
                                              screens: [screen]), .fullScreen, "служебные крошечные окна не считаем")
        XCTAssertEqual(MoonlightWindowMode.summary([W(layer: 0, frame: screen), W(layer: 25, frame: screen)]), "окон 2, слои 0,25")
        XCTAssertEqual(MoonlightWindowMode.summary([]), "окон 0")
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
        machine.reservedHandling = .pass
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
        XCTAssertEqual(chord(KeyCode.d, cmd, machine: &machine)[1], .hotKey(2))
    }

    func testCaptureModeSwallowsAndRunsAction() {
        var machine = MoonlightKeysMachine()
        machine.reserved = [screenshot]
        XCTAssertEqual(machine.reservedHandling, .capture, "по умолчанию ловим: Moonlight с захватом выключил горячие клавиши")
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
        XCTAssertEqual(MoonlightProbeOptions.parse(["--moonlight-keys-probe"])?.control, .press)
        XCTAssertEqual(MoonlightProbeOptions.parse(["--moonlight-keys-probe", "--moonlight-keys-ctrl=flags"])?.control, .flags)
    }

    // MARK: Функция: выключатели, ⌘Q, самопроверка, снимок для ПК

    func testOverridesTurnShortcutsOffAndOn() {
        let enabled = MoonlightShortcut.enabled(overrides: ["copy": false, "unknown": true])
        XCTAssertFalse(enabled.contains("copy"))
        XCTAssertTrue(enabled.contains("paste"))
        XCTAssertEqual(MoonlightShortcut.enabled(overrides: [:]), MoonlightShortcut.defaultEnabled)
        XCTAssertEqual(MoonlightShortcut.all.count, 40, "вся утверждённая таблица (с ⌘Tab и ⌥Tab, тест 321925a; ⌥⌘R, ⌥⌘D)")
    }

    @MainActor
    func testQuitSendsAltF4ByDefault() {
        var machine = MoonlightKeysMachine()
        XCTAssertTrue(machine.quitSendsAltF4, "тест 321925a: ⌘Q по умолчанию — Alt+F4 на ПК")
        let actions = chord(KeyCode.q, cmd, machine: &machine)
        XCTAssertEqual(actions[0], .replace([]), "Win на ПК не нажимается")
        XCTAssertEqual(actions[1], .replace(MoonlightShortcut.altF4))
        XCTAssertEqual(actions[2], .replace([]))
        XCTAssertEqual(actions[3], .replace([]), "Moonlight ⌘Q не видит и не закрывается")
        XCTAssertEqual(MoonlightShortcut.altF4, [KeyStroke(.flags, KeyCode.leftOption, KeyMods.option.flags),
                                                 KeyStroke(.down, KeyCode.f4, KeyMods.option.flags), KeyStroke(.up, KeyCode.f4, KeyMods.option.flags),
                                                 KeyStroke(.flags, KeyCode.leftOption, 0)], "⌥ — настоящим нажатием (SDL берёт его из flagsChanged)")
        var nothing = MoonlightKeysMachine()
        nothing.quitSendsAltF4 = false
        XCTAssertEqual(chord(KeyCode.q, cmd, machine: &nothing)[1], .replace([]), "настройка «Ничего» остаётся")
        XCTAssertTrue(MoonlightKeysService.quitSendsAltF4(nil), "не выбирали — Alt+F4")
        XCTAssertTrue(MoonlightKeysService.quitSendsAltF4("altF4"))
        XCTAssertFalse(MoonlightKeysService.quitSendsAltF4("none"), "выбрали «Ничего» — так и остаётся")
    }

    // MARK: Тест 321925a: горячие клавиши Mac Utils и ⌘Tab при Moonlight впереди

    func testCommandTabSwitchesMacAppsAndSendsNothingToPC() {
        var machine = MoonlightKeysMachine()
        let actions = chord(KeyCode.tab, cmd, machine: &machine)
        XCTAssertEqual(actions[0], .replace([]), "⌘ придержана")
        XCTAssertEqual(actions[1], .mac(.appSwitcher), "⌘Tab — переключатель программ Mac")
        XCTAssertEqual(actions[2], .replace([]), "отпускание Tab на ПК не уходит")
        XCTAssertEqual(actions[3], .replace([]), "и Win на ПК не нажимается")
        var reverse = MoonlightKeysMachine()
        XCTAssertEqual(chord(KeyCode.tab, cmdShift, machine: &reverse)[1], .mac(.appSwitcherReverse), "⇧⌘Tab — обратно")
        var off = MoonlightKeysMachine(enabled: MoonlightShortcut.defaultEnabled.subtracting(["appSwitch"]))
        XCTAssertEqual(chord(KeyCode.tab, cmd, machine: &off)[1], .replace([cmdDown, down(KeyCode.tab, cmd)]), "выключили — ⌘Tab уходит как есть")
    }

    func testOptionTabIsAltTabOnPC() {
        var machine = MoonlightKeysMachine()
        let optDown = KeyStroke(.flags, KeyCode.leftOption, opt)
        XCTAssertEqual(machine.process(optDown, front: true, synthetic: false), .pass, "⌥ — Alt на ПК")
        XCTAssertEqual(machine.process(down(KeyCode.tab, opt), front: true, synthetic: false), .replace([down(KeyCode.tab, opt), up(KeyCode.tab, opt)]),
                       "⌥Tab — Alt+Tab на ПК коротким тапом, Mac его не трогает")
        XCTAssertEqual(machine.process(up(KeyCode.tab, opt), front: true, synthetic: false), .replace([]), "настоящее отпускание — поглощено")
        let optShift = KeyMods([.option, .shift]).flags
        XCTAssertEqual(machine.process(down(KeyCode.tab, optShift), front: true, synthetic: false),
                       .replace([down(KeyCode.tab, optShift), up(KeyCode.tab, optShift)]), "⇧⌥Tab — Alt+Shift+Tab тапом")
        XCTAssertEqual(machine.process(up(KeyCode.tab, optShift), front: true, synthetic: false), .replace([]))
    }

    func testInjectedHotKeyFromLogiIsCaughtAtSessionLevel() {
        // Logi Options+: кнопка мыши → ⇧⌘X, вброшено в сеанс — нажатие и отпускание с флагами, без событий ⌘ и ⇧.
        var session = MoonlightKeysMachine()
        session.onlyHotKeys = true
        session.reserved = [screenshot]
        XCTAssertEqual(session.process(down(KeyCode.x, cmdShift), front: true, synthetic: false), .hotKey(2), "действие снимка")
        XCTAssertEqual(session.process(up(KeyCode.x, cmdShift), front: true, synthetic: false), .replace([]), "в стрим не уходит")
        XCTAssertEqual(session.process(down(KeyCode.c, cmd), front: true, synthetic: false), .pass, "замен во втором перехвате нет")
        XCTAssertEqual(session.process(down(KeyCode.tab, cmd), front: true, synthetic: false), .mac(.appSwitcher), "⌘Tab из Logi тоже")
        XCTAssertEqual(session.process(up(KeyCode.tab, cmd), front: true, synthetic: false), .replace([]))
        XCTAssertEqual(session.process(down(KeyCode.x, cmdShift), front: false, synthetic: false), .pass, "Moonlight не впереди — как есть")
        XCTAssertEqual(session.process(down(KeyCode.x, cmdShift), front: true, synthetic: true), .pass, "свои события — как есть")
    }

    @MainActor
    func testSessionTapOnlyForHIDReplacement() {
        let hid = MoonlightKeysTap(level: .hid)
        XCTAssertEqual(MoonlightKeysTap.sessionHotKeys(for: hid)?.level, .session)
        XCTAssertEqual(MoonlightKeysTap.sessionHotKeys(for: hid)?.machine.onlyHotKeys, true)
        XCTAssertNil(MoonlightKeysTap.sessionHotKeys(for: MoonlightKeysTap(level: .session)), "замена и так в сеансе")
    }

    func testEscapeHidesStreamAndShowsItAgain() {
        XCTAssertEqual(MoonlightEscape.step(moonlightFront: true, moonlightRunning: true, hiddenByEscape: false), .hideStream)
        XCTAssertEqual(MoonlightEscape.step(moonlightFront: false, moonlightRunning: true, hiddenByEscape: true), .showStream,
                       "повторно — снова стрим")
        XCTAssertEqual(MoonlightEscape.step(moonlightFront: false, moonlightRunning: true, hiddenByEscape: false), .open,
                       "Moonlight открыт, но не прятали — как обычно")
        XCTAssertEqual(MoonlightEscape.step(moonlightFront: false, moonlightRunning: false, hiddenByEscape: true), .open)
        struct App { let bundle: String?; let pid: pid_t; let alive: Bool }
        let recent = [App(bundle: MoonlightKeys.bundleID, pid: 10, alive: true), App(bundle: StreamApps.muStream, pid: 11, alive: true), App(bundle: "own", pid: 1, alive: true),
                      App(bundle: "gone", pid: 20, alive: false), App(bundle: "com.apple.Safari", pid: 30, alive: true)]
        let previous = MoonlightEscape.previous(in: recent, bundle: \.bundle, pid: \.pid, alive: \.alive,
                                                streams: StreamApps.all, ownPID: 1)
        XCTAssertEqual(previous?.pid, 30, "прошлая программа: не стрим, не Mac Utils, живая")
    }

    /// ⌃⌥⌘W прячет тот стрим, что впереди, и возвращает его же.
    func testEscapeTargetsTheStreamInFront() {
        let moonlight = MoonlightKeys.bundleID, mu = StreamApps.muStream
        XCTAssertEqual(StreamApps.target(front: moonlight, moonlightFront: true, hidden: nil), moonlight)
        XCTAssertEqual(StreamApps.target(front: mu, moonlightFront: false, hidden: nil), mu)
        XCTAssertEqual(StreamApps.target(front: mu, moonlightFront: false, hidden: moonlight), mu, "впереди важнее спрятанного")
        XCTAssertEqual(StreamApps.target(front: "com.apple.finder", moonlightFront: false, hidden: mu), mu)
        XCTAssertNil(StreamApps.target(front: "com.apple.finder", moonlightFront: false, hidden: nil), "открыть «Рабочий стол ПК», как обычно")
    }

    func testSelfTestTableHasEveryShortcutWithoutSystem() {
        XCTAssertEqual(MoonlightKeysSelfTest.failures(reserved: [screenshot]), [], "вся таблица в обоих режимах Ctrl")
        let lines = MoonlightKeysSelfTest.lines(reserved: [screenshot], control: .press)
        XCTAssertEqual(lines.count, MoonlightShortcut.all.count + 6 + 1 + 1 + 2 + 1 + 3,
                       "таблица; ⇧⌘Tab, ⌘Tab из Logi, ⌘Q удержан, ⌘ отдельно, ⌘E, ⌥⇧ отдельно; ⌥+клавиша; снимок удержан; снимок с клавиатуры и из Logi; ⌘Q «Ничего»")
        XCTAssertEqual(lines.first { $0.contains("⌘Tab → программы Mac (на ПК ничего):") },
                       "клавиши Moonlight, самопроверка (Ctrl press): ⌘Tab → программы Mac (на ПК ничего): ничего; на Mac: переключатель программ")
        XCTAssertEqual(lines.first { $0.contains("⌥Tab → Alt+Tab на ПК:") },
                       "клавиши Moonlight, самопроверка (Ctrl press): ⌥Tab → Alt+Tab на ПК: модификатор 58 Alt, вниз 48 Alt, вверх 48 Alt, модификатор 58 —")
        XCTAssertEqual(lines.first { $0.contains("горячая клавиша Mac Utils 2 из Logi") },
                       "клавиши Moonlight, самопроверка (Ctrl press): горячая клавиша Mac Utils 2 из Logi (сеанс) → действие Mac Utils: ничего; на Mac: горячая клавиша 2")
        XCTAssertEqual(lines.first { $0.contains("⌘Q → Alt+F4") },
                       "клавиши Moonlight, самопроверка (Ctrl press): ⌘Q → Alt+F4 (Moonlight не закрывается): модификатор 58 Alt, вниз 118 Alt, вверх 118 Alt, модификатор 58 —")
        XCTAssertEqual(lines.first { $0.contains("⌘Q с настройкой «Ничего»") },
                       "клавиши Moonlight, самопроверка (Ctrl press): ⌘Q с настройкой «Ничего»: ничего")
        XCTAssertEqual(lines.first { $0.contains("⌘C → Ctrl+C:") },
                       "клавиши Moonlight, самопроверка (Ctrl press): ⌘C → Ctrl+C: модификатор 59 Ctrl, вниз 8 Ctrl, вверх 8 Ctrl, модификатор 59 —",
                       "Ctrl нажимается настоящим событием, ⌘ на ПК не уходит")
        XCTAssertEqual(MoonlightKeysSelfTest.lines(reserved: [], control: .flags).first { $0.contains("⌘C → Ctrl+C:") },
                       "клавиши Moonlight, самопроверка (Ctrl flags): ⌘C → Ctrl+C: вниз 8 Ctrl, вверх 8 Ctrl")
        XCTAssertEqual(lines.first { $0.contains("⌘ отдельно → Win") },
                       "клавиши Moonlight, самопроверка (Ctrl press): ⌘ отдельно → Win: модификатор 55 ⌘, модификатор 55 —")
    }

    @MainActor
    func testScreenshotToastBeforeAndAfterLink() throws {
        let image = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        XCTAssertNil(MoonlightScreenshot.delivered(image, moonlightWasFront: false, sink: nil), "снимок не из Moonlight — обычный тост")
        PCAppName.reset() // ПК ещё не связан — запасное имя «MU Station»
        XCTAssertEqual(MoonlightScreenshot.delivered(image, moonlightWasFront: true, sink: nil),
                       "Скопировано на Mac. На ПК — после связи с MU Station")
        let sink = FakeSink()
        XCTAssertEqual(MoonlightScreenshot.delivered(image, moonlightWasFront: true, sink: sink),
                       "Скопировано на Mac. На ПК — после связи с MU Station", "связи нет — на ПК не отправляем")
        sink.needsUpdate = true
        PCAppName.update("Mac Utils Share") // на связи старый ПК: его имя из hello.app
        defer { PCAppName.reset() }
        XCTAssertEqual(MoonlightScreenshot.delivered(image, moonlightWasFront: true, sink: sink),
                       "Скопировано на Mac. Чтобы и на ПК — обновите Mac Utils Share на ПК", "на связи, но Share без clip-image")
        XCTAssertEqual(sink.sent, 0)
        sink.needsUpdate = false
        sink.isLinked = true
        XCTAssertEqual(MoonlightScreenshot.delivered(image, moonlightWasFront: true, sink: sink), "Скопировано на Mac и на ПК")
        XCTAssertEqual(sink.sent, 1)
    }

    @MainActor
    func testInternalOptionsAndLaunchKeys() throws {
        let name = "moonlight-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let base = MoonlightKeysService.options(defaults: defaults, arguments: [])
        XCTAssertEqual(base.level, .hid)
        XCTAssertEqual(base.route, .hid)
        XCTAssertEqual(base.control, .press)
        XCTAssertEqual(base.shot, .capture, "тест 321925a: горячие клавиши Mac Utils ловим сами")
        defaults.set("hid", forKey: "moonlightKeysTapLevel")
        defaults.set("session", forKey: "moonlightKeysPostRoute")
        defaults.set("capture", forKey: "moonlightKeysShot")
        let stored = MoonlightKeysService.options(defaults: defaults, arguments: [])
        XCTAssertEqual(stored.level, .hid)
        XCTAssertEqual(stored.route, .session)
        XCTAssertEqual(stored.shot, .capture)
        let launched = MoonlightKeysService.options(defaults: defaults, arguments: ["--moonlight-keys-tap=session"])
        XCTAssertEqual(launched.level, .session, "ключ запуска важнее")
        defaults.set("flags", forKey: "moonlightKeysCtrl")
        XCTAssertEqual(MoonlightKeysService.options(defaults: defaults, arguments: []).control, .flags)
        XCTAssertEqual(MoonlightKeysService.options(defaults: defaults, arguments: ["--moonlight-keys-ctrl=press"]).control, .press)
        XCTAssertEqual(launched.shot, .capture)
    }
}

@MainActor
private final class FakeSink: PCClipboardSink {
    var isLinked = false
    var needsUpdate = false
    var sent = 0
    func sendImage(_ image: CGImage) { sent += 1 }
}

/// Детектор «Moonlight впереди» и ключи проверки без Moonlight (28.11, полноэкранный режим).
final class MoonlightFrontTests: XCTestCase {
    let moonlight = MoonlightKeys.bundleID

    func testFrontByBundleAndLivePID() {
        XCTAssertEqual(MoonlightFront.decide(frontBundle: moonlight, frontPID: 500, running: [500], target: moonlight), .front(500))
        XCTAssertEqual(MoonlightFront.decide(frontBundle: "com.apple.finder", frontPID: 77, running: [500], target: moonlight), .runningNotFront)
        XCTAssertEqual(MoonlightFront.decide(frontBundle: "com.apple.finder", frontPID: 77, running: [], target: moonlight), .notRunning)
    }

    func testTwoProcessesAndChangedPID() {
        XCTAssertEqual(MoonlightFront.decide(frontBundle: moonlight, frontPID: 601, running: [500, 601], target: moonlight), .front(601),
                       "два процесса Moonlight — впереди тот, что спереди")
        XCTAssertEqual(MoonlightFront.decide(frontBundle: moonlight, frontPID: 500, running: [601], target: moonlight), .runningNotFront,
                       "Moonlight перезапущен: старый pid в кэше уже мёртв — не впереди, пока не придёт новая активация")
        XCTAssertEqual(MoonlightFront.decide(frontBundle: moonlight, frontPID: nil, running: [601], target: moonlight), .runningNotFront)
        XCTAssertEqual(MoonlightFront.decide(frontBundle: "com.apple.Terminal", frontPID: 9, running: [9], target: "com.apple.Terminal"), .front(9),
                       "цель для отладки (--moonlight-keys-target)")
    }

    func testCLIRequest() {
        XCTAssertNil(MoonlightKeysCLI.parse([]))
        XCTAssertNil(MoonlightKeysCLI.parse(["--moonlight-keys-target=com.apple.Terminal"]), "цель одна — обычный запуск")
        XCTAssertEqual(MoonlightKeysCLI.parse(["--moonlight-keys-selftest"])?.selfTest, true)
        let detect = MoonlightKeysCLI.parse(["--moonlight-keys-detect=10", "--moonlight-keys-target=com.apple.Terminal"])
        XCTAssertEqual(detect?.detectSeconds, 10)
        XCTAssertEqual(detect?.target, "com.apple.Terminal")
        XCTAssertNil(MoonlightKeysCLI.parse(["--moonlight-keys-detect=0"]))
        XCTAssertEqual(MoonlightKeysCLI.parse(["--moonlight-keys-detect=99999"])?.detectSeconds, 600)
    }

    func testDetectLine() {
        XCTAssertEqual(MoonlightKeysCLI.detectLine(front: (moonlight, 500), state: .front(500), window: "на весь экран (окон 1, слои 0)"),
                       "детектор: впереди com.moonlight-stream.Moonlight pid 500 → Moonlight впереди (pid 500); окно на весь экран (окон 1, слои 0)")
    }

    @MainActor
    func testSelfTestRunPrintsAndExitsZero() {
        var printed: [String] = []
        let code = MoonlightKeysCLI.run(arguments: ["MacUtils", "--moonlight-keys-selftest"], reserved: { [] }, output: { printed.append($0) })
        XCTAssertEqual(code, 0)
        XCTAssertEqual(printed.last, "самопроверка: всё верно (\(MoonlightShortcut.all.count) замен, \(MoonlightKeysSelfTest.cases(reserved: []).count) случаев, оба режима Ctrl)")
        XCTAssertNil(MoonlightKeysCLI.run(arguments: ["MacUtils"], reserved: { [] }, output: { printed.append($0) }), "обычный запуск")
    }
}

/// Ревью #231: петля, свои события, экран с вырезом, итоговая строка, ⌘-режим сервиса.
final class MoonlightSafetyTests: XCTestCase {
    func testOwnEventBySecondSign() {
        XCTAssertTrue(MoonlightKeys.isOwn(userData: MoonlightKeys.marker, sourcePID: 0, ownPID: 42))
        XCTAssertTrue(MoonlightKeys.isOwn(userData: 0, sourcePID: 42, ownPID: 42), "пометка потерялась через HID — узнаём по отправителю")
        XCTAssertFalse(MoonlightKeys.isOwn(userData: 0, sourcePID: 0, ownPID: 42), "событие с клавиатуры")
        XCTAssertFalse(MoonlightKeys.isOwn(userData: 0, sourcePID: 7, ownPID: 42), "чужая программа")
    }

    func testLoopFuseTripsOnLoopOnly() {
        // Петля — сотни своих последовательностей в секунду.
        var loop = LoopFuse()
        var tripped = false
        for i in 0..<300 where !tripped { tripped = loop.record(at: 10 + Double(i) * 0.002) }
        XCTAssertTrue(tripped, "петля — срабатывает")
        // Удержание замены (⌘Z) с самым быстрым автоповтором — 30 мс, 3 с: автоповтор не считается вовсе.
        var held = LoopFuse()
        XCTAssertFalse(held.record(at: 0), "первое нажатие")
        for i in 0..<100 { XCTAssertFalse(held.record(at: 0.5 + Double(i) * 0.03, autorepeat: true), "автоповтор \(i)") }
        // И даже если пометки автоповтора нет — 33 в секунду ниже порога.
        var unmarked = LoopFuse()
        for i in 0..<100 { XCTAssertFalse(unmarked.record(at: Double(i) * 0.03), "повтор без пометки \(i)") }
        var typing = LoopFuse()
        for i in 0..<100 { XCTAssertFalse(typing.record(at: Double(i) * 0.1), "обычный набор") }
    }

    func testNotchFullScreenCoversMostOfDisplay() {
        let screen = CGRect(x: 0, y: 0, width: 1710, height: 1112)
        let belowNotch = CGRect(x: 0, y: 37, width: 1710, height: 1075)
        typealias W = MoonlightWindowMode.Window
        XCTAssertEqual(MoonlightWindowMode.of(frontmost: true, windows: [W(layer: 0, frame: belowNotch)], screens: [screen]), .fullScreen,
                       "окно под вырезом (−37 pt) — всё равно на весь экран")
        XCTAssertEqual(MoonlightWindowMode.of(frontmost: false, windows: [W(layer: 0, frame: belowNotch)], screens: [screen]), .windowed)
        XCTAssertGreaterThanOrEqual(MoonlightWindowMode.coverage(belowNotch, of: screen), 0.95)
        XCTAssertLessThan(MoonlightWindowMode.coverage(CGRect(x: 0, y: 0, width: 1280, height: 800), of: screen), 0.95)
    }

    @MainActor
    func testServiceReadsCommandModeAndLogsFullCombination() throws {
        let name = "moonlight-cmd-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(MoonlightKeysService.options(defaults: defaults, arguments: []).commandMode, .hide)
        defaults.set("pass", forKey: "moonlightKeysCmd")
        XCTAssertEqual(MoonlightKeysService.options(defaults: defaults, arguments: []).commandMode, .pass)
        XCTAssertEqual(MoonlightKeysService.options(defaults: defaults, arguments: ["--moonlight-keys-cmd=hide"]).commandMode, .hide)
        XCTAssertEqual(MoonlightKeysService.summary(MoonlightProbeOptions()),
                       "перехват hid, Ctrl press, свои события hid, ⌘ hide, скриншот capture")
    }
}

/// Ревью #239: автоповтор, модификаторы горячих клавиш, перехват на подменах.
final class MoonlightReview239Tests: XCTestCase {
    let cmd = KeyMods.command.flags
    let cmdShift = KeyMods([.command, .shift]).flags
    let opt = KeyMods.option.flags
    let screenshot = MoonlightReservedKey(id: 2, keyCode: Int(KeyCode.x), carbonModifiers: 0x0100 | 0x0200)
    private let cmdDown = KeyStroke(.flags, MoonlightKeys.keyLeftCommand, KeyMods.command.flags)
    private let cmdUp = KeyStroke(.flags, MoonlightKeys.keyLeftCommand, 0)
    private func down(_ code: Int64, _ flags: UInt64) -> KeyStroke { KeyStroke(.down, code, flags) }
    private func up(_ code: Int64, _ flags: UInt64) -> KeyStroke { KeyStroke(.up, code, flags) }


    private func flags(_ code: Int64, _ flags: UInt64) -> KeyStroke { KeyStroke(.flags, code, flags) }
    private func repeated(_ code: Int64, _ flags: UInt64) -> KeyStroke { KeyStroke(.down, code, flags, isRepeat: true) }
    /// ⌥⇧H (горячая клавиша Mac Utils, как 37 в журнале 321925a) и ⌃⌥⌘W («Рабочий стол ПК»).
    let optShiftH = MoonlightReservedKey(id: 37, keyCode: Int(KeyCode.h), carbonModifiers: 0x0800 | 0x0200)
    let desktop = MoonlightReservedKey(id: 44, keyCode: Int(KeyCode.w), carbonModifiers: 0x1000 | 0x0800 | 0x0100)

    func testHeldCommandQSendsAltF4OncePerPress() {
        var machine = MoonlightKeysMachine()
        XCTAssertEqual(machine.process(cmdDown, front: true, synthetic: false), .replace([]))
        XCTAssertEqual(machine.process(down(KeyCode.q, cmd), front: true, synthetic: false), .replace(MoonlightShortcut.altF4))
        for _ in 0..<4 {
            XCTAssertEqual(machine.process(repeated(KeyCode.q, cmd), front: true, synthetic: false), .replace([]),
                           "автоповтор ⌘Q — ничего: не пять закрытых программ и не «Завершение работы»")
        }
        XCTAssertEqual(machine.process(up(KeyCode.q, cmd), front: true, synthetic: false), .replace([]))
        XCTAssertEqual(machine.process(down(KeyCode.q, cmd), front: true, synthetic: false), .replace(MoonlightShortcut.altF4),
                       "новое нажатие — снова Alt+F4")
        XCTAssertEqual(machine.process(up(KeyCode.q, cmd), front: true, synthetic: false), .replace([]))
        XCTAssertEqual(machine.process(cmdUp, front: true, synthetic: false), .replace([]), "⌘ на ПК так и не нажималась")

        // Перехват сбрасывали посреди удержания: первый же автоповтор — ничего, и ⌘Q в Moonlight не уходит.
        var reset = MoonlightKeysMachine()
        _ = reset.process(cmdDown, front: true, synthetic: false)
        reset.reset()
        XCTAssertEqual(reset.process(repeated(KeyCode.q, cmd), front: true, synthetic: false), .replace([]))
        XCTAssertEqual(reset.process(down(KeyCode.q, cmd), front: true, synthetic: false), .replace([]),
                       "нажатие ⌘ потерялось — Alt+F4 не шлём (Win могла уйти), но и Moonlight не закрываем")

        // Замены-сочетания повторяются, как на Mac (держат ⌘Z — отменяется много раз).
        var undo = MoonlightKeysMachine()
        _ = undo.process(cmdDown, front: true, synthetic: false)
        XCTAssertEqual(undo.process(down(KeyCode.z, cmd), front: true, synthetic: false), .modify(down(KeyCode.z, KeyMods.control.flags)))
        XCTAssertEqual(undo.process(repeated(KeyCode.z, cmd), front: true, synthetic: false), .modify(down(KeyCode.z, KeyMods.control.flags)))
        XCTAssertTrue(MoonlightShortcut.all.first { $0.id == "quit" }!.oncePerPress)
        XCTAssertTrue(MoonlightShortcut.all.first { $0.id == "lock" }!.oncePerPress)
        XCTAssertFalse(MoonlightShortcut.all.first { $0.id == "deleteLine" }!.oncePerPress, "⌘⌫ повторяется")
    }

    func testHeldHotKeyRunsOnce() {
        var machine = MoonlightKeysMachine()
        machine.reserved = [screenshot]
        _ = machine.process(cmdDown, front: true, synthetic: false)
        _ = machine.process(flags(56, cmdShift), front: true, synthetic: false)
        XCTAssertEqual(machine.process(down(KeyCode.x, cmdShift), front: true, synthetic: false), .hotKey(2))
        XCTAssertEqual(machine.process(repeated(KeyCode.x, cmdShift), front: true, synthetic: false), .replace([]), "снимок — один раз")
        XCTAssertEqual(machine.process(up(KeyCode.x, cmdShift), front: true, synthetic: false), .replace([]))
        var session = MoonlightKeysMachine()
        session.onlyHotKeys = true
        session.reserved = [screenshot]
        XCTAssertEqual(session.process(repeated(KeyCode.x, cmdShift), front: true, synthetic: false), .replace([]))
    }

    func testHotKeyModifiersNeverReachPC() {
        // ⌥⇧H: ⌥⇧ на Windows — смена раскладки. Ни ⌥, ни ⇧, ни их отпускание на ПК не уходят.
        var machine = MoonlightKeysMachine()
        machine.reserved = [optShiftH, desktop]
        let optShift = KeyMods([.option, .shift]).flags
        XCTAssertEqual(machine.process(flags(58, opt), front: true, synthetic: false), .replace([]), "⌥ придержан")
        XCTAssertTrue(machine.holdsModifiers)
        XCTAssertEqual(machine.process(flags(56, optShift), front: true, synthetic: false), .replace([]), "⇧ придержан")
        XCTAssertEqual(machine.process(down(KeyCode.h, optShift), front: true, synthetic: false), .hotKey(37))
        XCTAssertFalse(machine.holdsModifiers)
        XCTAssertEqual(machine.process(up(KeyCode.h, optShift), front: true, synthetic: false), .replace([]))
        XCTAssertEqual(machine.process(flags(56, opt), front: true, synthetic: false), .replace([]), "отпускание ⇧ — тоже нет")
        XCTAssertEqual(machine.process(flags(58, 0), front: true, synthetic: false), .replace([]), "отпускание ⌥ — тоже нет")

        // ⌃⌥⌘W, нажатые в порядке ⌃, ⌥, ⌘: ⌘ после ⌥ тоже придержана — ни Ctrl, ни Alt, ни Win.
        let ctrl = KeyMods.control.flags, ctrlOpt = KeyMods([.control, .option]).flags, all = KeyMods([.control, .option, .command]).flags
        let presses = [flags(59, ctrl), flags(58, ctrlOpt), flags(MoonlightKeys.keyLeftCommand, all)]
        for stroke in presses { XCTAssertEqual(machine.process(stroke, front: true, synthetic: false), .replace([]), "\(stroke)") }
        XCTAssertEqual(machine.process(down(KeyCode.w, all), front: true, synthetic: false), .hotKey(44))
        XCTAssertEqual(machine.process(up(KeyCode.w, all), front: true, synthetic: false), .replace([]))
        for stroke in [flags(MoonlightKeys.keyLeftCommand, ctrlOpt), flags(58, ctrl), flags(59, 0)] {
            XCTAssertEqual(machine.process(stroke, front: true, synthetic: false), .replace([]), "отпускание \(stroke)")
        }
        XCTAssertFalse(machine.holdsModifiers)
        XCTAssertEqual(MoonlightKeysSelfTest.failures(reserved: [optShiftH, desktop, screenshot]), [])
    }

    func testHeldModifiersGoToPCWhenNoHotKeyFollows() {
        var machine = MoonlightKeysMachine()
        machine.reserved = [optShiftH]
        let optShift = KeyMods([.option, .shift]).flags
        // ⌥⇧ отдельно — переключить раскладку Windows: на ПК всё, как нажали.
        _ = machine.process(flags(58, opt), front: true, synthetic: false)
        _ = machine.process(flags(56, optShift), front: true, synthetic: false)
        XCTAssertEqual(machine.process(flags(56, opt), front: true, synthetic: false),
                       .replace([flags(58, opt), flags(56, optShift), flags(56, opt)]),
                       "одной последовательностью: придержанные нажатия, потом отпускание")
        XCTAssertEqual(machine.process(flags(58, 0), front: true, synthetic: false), .pass)

        // ⌥ + другая клавиша: ⌥ и клавиша — одной последовательностью своих событий, ⌥ раньше.
        _ = machine.process(flags(58, opt), front: true, synthetic: false)
        XCTAssertEqual(machine.process(down(KeyCode.r, opt), front: true, synthetic: false), .replace([flags(58, opt), down(KeyCode.r, opt)]))
        XCTAssertEqual(machine.process(up(KeyCode.r, opt), front: true, synthetic: false), .pass)
        XCTAssertEqual(machine.process(flags(58, 0), front: true, synthetic: false), .pass)

        // Таймер, кнопка мыши: держат ⌥ без клавиши (игра) — уходит на ПК.
        _ = machine.process(flags(58, opt), front: true, synthetic: false)
        XCTAssertEqual(machine.releaseHeldModifiers(), [flags(58, opt)])
        XCTAssertFalse(machine.holdsModifiers)
        XCTAssertEqual(machine.process(flags(58, 0), front: true, synthetic: false), .pass, "отпускание — как есть")
        XCTAssertEqual(MoonlightKeysMachine.modifierHoldLimit, 0.3)

        // ⌃ не начинает ни одну горячую клавишу — не придерживается; режим «пропускать горячие клавиши» — тоже.
        XCTAssertEqual(machine.process(flags(59, KeyMods.control.flags), front: true, synthetic: false), .pass)
        _ = machine.process(flags(59, 0), front: true, synthetic: false)
        var passing = MoonlightKeysMachine()
        passing.reserved = [optShiftH]
        passing.reservedHandling = .pass
        XCTAssertEqual(passing.process(flags(58, opt), front: true, synthetic: false), .pass)
        // Moonlight ушёл с переднего плана — придержанное забыто, на ПК не уходит.
        _ = machine.process(flags(58, opt), front: true, synthetic: false)
        XCTAssertEqual(machine.process(down(KeyCode.r, opt), front: false, synthetic: false), .pass)
        XCTAssertFalse(machine.holdsModifiers)
    }

    func testLoneShiftIsNotHeldControlIs() {
        // 06.12 («зажимает и печатает буквы»): одиночный ⇧ на Windows сам ничего не делает — не придерживается, заглавная
        // буква уходит настоящими событиями. ⌃ придерживается: горячие клавиши Mac Utils с ⌃ не дают на ПК ничего.
        var machine = MoonlightKeysMachine()
        machine.reserved = [screenshot, desktop]  // ⇧ ⊂ ⇧⌘X, ⌃ ⊂ ⌃⌥⌘W
        let shift = KeyMods.shift.flags, ctrl = KeyMods.control.flags
        XCTAssertFalse(MoonlightKeysMachine.holdsAlone(.shift))
        XCTAssertTrue(MoonlightKeysMachine.holdsAlone(.control))
        XCTAssertTrue(MoonlightKeysMachine.holdsAlone(.option))
        XCTAssertTrue(MoonlightKeysMachine.holdsAlone([.option, .shift]), "⌥⇧ — раскладка Windows")
        for stroke in [flags(56, shift), down(KeyCode.a, shift), up(KeyCode.a, shift), flags(56, 0)] {
            XCTAssertEqual(machine.process(stroke, front: true, synthetic: false), .pass, "\(stroke)")
            XCTAssertFalse(machine.holdsModifiers)
        }
        XCTAssertEqual(machine.process(flags(59, ctrl), front: true, synthetic: false), .replace([]), "⌃ придержан")
        XCTAssertEqual(machine.process(down(KeyCode.c, ctrl), front: true, synthetic: false),
                       .replace([flags(59, ctrl), down(KeyCode.c, ctrl)]), "на ПК Ctrl+C, а не «c»")
        XCTAssertEqual(machine.process(up(KeyCode.c, ctrl), front: true, synthetic: false), .pass)
        XCTAssertEqual(machine.process(flags(59, 0), front: true, synthetic: false), .pass)
        // ⇧, затем ⌘ и X (⇧⌘X — снимок Mac Utils): ⇧ уже на ПК, ⌘ придержана, X — горячая клавиша; отпускание ⇧ — как есть.
        let cmdShift = KeyMods([.command, .shift]).flags
        XCTAssertEqual(machine.process(flags(56, shift), front: true, synthetic: false), .pass)
        XCTAssertEqual(machine.process(flags(MoonlightKeys.keyLeftCommand, cmdShift), front: true, synthetic: false), .replace([]))
        XCTAssertEqual(machine.process(down(KeyCode.x, cmdShift), front: true, synthetic: false), .hotKey(2))
        XCTAssertEqual(machine.process(up(KeyCode.x, cmdShift), front: true, synthetic: false), .replace([]))
        XCTAssertEqual(machine.process(flags(MoonlightKeys.keyLeftCommand, shift), front: true, synthetic: false), .replace([]), "Win на ПК не нажималась")
        XCTAssertEqual(machine.process(flags(56, 0), front: true, synthetic: false), .pass)

    }

    func testHeldOptionAndReplacementGoAsOneSequence() {
        // Повторное ревью #239: клавиша не должна обгонять придержанный модификатор — всё одной последовательностью.
        var machine = MoonlightKeysMachine()
        // ⌥ придержан (⌥Space), ⌥← → Ctrl+← — ⌥ и замена одной последовательностью., ⌥← → Ctrl+← — ⌥ и замена одной последовательностью.
        machine.reserved = [MoonlightReservedKey(id: 38, keyCode: Int(KeyCode.space), carbonModifiers: 0x0800)]
        machine.controlMode = .flags
        _ = machine.process(flags(58, opt), front: true, synthetic: false)
        XCTAssertEqual(machine.process(down(KeyCode.left, opt), front: true, synthetic: false),
                       .replace([flags(58, opt), down(KeyCode.left, KeyMods.control.flags)]))
    }

    func testModifierDownByDeviceBitOrFamily() {
        XCTAssertEqual(flags(56, KeyMods.shift.flags).modifierDown, true)
        XCTAssertEqual(flags(60, KeyMods.shift.flags).modifierDown, false, "правый ⇧ отпущен, левый держат")
        XCTAssertEqual(flags(56, KeyFlags.shift).modifierDown, true, "без битов сторон — по общему биту")
        XCTAssertEqual(flags(56, 0).modifierDown, false)
        XCTAssertNil(flags(57, 0).modifierDown, "Caps Lock — не модификатор сочетаний")
        XCTAssertNil(down(KeyCode.a, 0).modifierDown)
    }

    // MARK: Перехват на подменах (без системного перехвата и без отправки)

    @MainActor
    private func fakeTap(reserved: [MoonlightReservedKey] = [], control: MoonlightKeysMachine.ControlMode = .press,
                         front: pid_t? = 42) -> (MoonlightKeysTap, Box) {
        var machine = MoonlightKeysMachine()
        machine.controlMode = control
        let tap = MoonlightKeysTap(level: .hid, machine: machine)
        let box = Box()
        tap.frontPID = { front }
        tap.post = { strokes, _, _ in
            box.posted.append(strokes)
            box.sequence.append("клавиши")
        }
        tap.postEvent = { event in
            box.events.append(event)
            box.sequence.append("мышь")
        }
        tap.reservedKeys = { reserved }
        tap.onMac = { box.mac.append($0) }
        tap.onHotKey = { box.hotKeys.append($0) }
        tap.bypass = { box.bypassCalls += 1; return box.bypass }
        return (tap, box)
    }

    @MainActor
    private final class Box {
        var posted: [[KeyStroke]] = []
        var events: [CGEvent] = []
        var sequence: [String] = []
        var mac: [MoonlightMacAction] = []
        var hotKeys: [UInt32] = []
        var bypass = false
        var bypassCalls = 0
    }

    private func event(_ stroke: KeyStroke) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(stroke.keyCode), keyDown: stroke.kind != .up)!
        if stroke.kind == .flags { event.type = .flagsChanged }
        event.flags = CGEventFlags(rawValue: stroke.flags)
        if stroke.isRepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        // Как с клавиатуры: отправитель — не этот процесс (иначе второй признак «своего» пропустит событие).
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 1)
        return event
    }

    private func type(_ stroke: KeyStroke) -> CGEventType {
        switch stroke.kind {
        case .down: return .keyDown
        case .up: return .keyUp
        case .flags: return .flagsChanged
        }
    }

    @MainActor
    private func send(_ tap: MoonlightKeysTap, _ stroke: KeyStroke) -> (pass: Bool, event: CGEvent) {
        let event = event(stroke)
        return (tap.handle(type: type(stroke), event: event), event)
    }

    @MainActor
    func testTapMarksModifiedEventAsOwn() {
        // Режим Ctrl `flags`: ⌘C → Ctrl+C меняется на месте — и помечается своим, второй перехват его не тронет.
        let (tap, box) = fakeTap(control: .flags)
        XCTAssertFalse(send(tap, cmdDown).pass, "⌘ придержана")
        let result = send(tap, down(KeyCode.c, cmd))
        XCTAssertTrue(result.pass)
        XCTAssertEqual(result.event.flags.rawValue & KeyFlags.control, KeyFlags.control)
        XCTAssertEqual(result.event.getIntegerValueField(.eventSourceUserData), MoonlightKeys.marker)
        XCTAssertEqual(box.posted, [])
        var session = MoonlightKeysMachine()
        session.onlyHotKeys = true
        session.reserved = [MoonlightReservedKey(id: 9, keyCode: Int(KeyCode.c), carbonModifiers: 0x1000)]
        let own = MoonlightKeys.isOwn(userData: result.event.getIntegerValueField(.eventSourceUserData), sourcePID: 0)
        XCTAssertEqual(session.process(down(KeyCode.c, KeyMods.control.flags), front: true, synthetic: own), .pass,
                       "⌃C замены не принят за горячую клавишу ⌃C")
    }

    @MainActor
    func testTapBypassGivesEverythingToOpenSwitcher() {
        let (tap, box) = fakeTap()
        XCTAssertFalse(send(tap, cmdDown).pass)
        XCTAssertFalse(send(tap, down(KeyCode.tab, cmd)).pass, "⌘Tab поглощён")
        XCTAssertEqual(box.mac, [.appSwitcher])
        // Переключатель открыт: Tab, ⇧, Esc, отпускание ⌘ — ему как есть, без замен и без Win на ПК.
        box.bypass = true
        XCTAssertTrue(send(tap, up(KeyCode.tab, cmd)).pass)
        XCTAssertTrue(send(tap, down(KeyCode.tab, cmd)).pass)
        XCTAssertTrue(send(tap, down(KeyCode.c, cmd)).pass, "⌘C в переключателе — не Ctrl+C")
        XCTAssertTrue(send(tap, cmdUp).pass, "отпускание ⌘ — выбор в переключателе")
        XCTAssertEqual(box.mac, [.appSwitcher], "в переключателе ⌘Tab не вызывает его заново")
        XCTAssertEqual(box.posted, [], "на ПК ничего, Win не нажата")
        // Закрылся: состояние забыто — следующее ⌘ снова придержано.
        box.bypass = false
        XCTAssertFalse(send(tap, cmdDown).pass)
        XCTAssertEqual(send(tap, cmdUp).pass, false)
        XCTAssertEqual(box.posted, [[cmdDown, cmdUp]], "⌘ отдельно — Win, как обычно")
        // Свои события и Moonlight не впереди — переключатель не спрашиваем.
        let calls = box.bypassCalls
        let own = event(down(KeyCode.a, 0))
        own.setIntegerValueField(.eventSourceUserData, value: MoonlightKeys.marker)
        XCTAssertTrue(MoonlightKeys.isOwn(userData: own.getIntegerValueField(.eventSourceUserData), sourcePID: 1))
        XCTAssertTrue(tap.handle(type: .keyDown, event: own))
        let (away, awayBox) = fakeTap(front: nil)
        XCTAssertTrue(send(away, down(KeyCode.tab, cmd)).pass)
        XCTAssertEqual(box.bypassCalls, calls)
        XCTAssertEqual(awayBox.bypassCalls, 0)
    }

    @MainActor
    func testTapPostsHeldModifierBeforeOtherKeyOrClick() {
        let (tap, box) = fakeTap(reserved: [optShiftH])
        XCTAssertFalse(send(tap, flags(58, opt)).pass, "⌥ придержан")
        XCTAssertEqual(box.posted, [])
        XCTAssertFalse(send(tap, down(KeyCode.r, opt)).pass, "исходная клавиша поглощена")
        XCTAssertEqual(box.posted, [[flags(58, opt), down(KeyCode.r, opt)]], "⌥ и клавиша — одной последовательностью, ⌥ раньше")
        // ⌥⇧H — горячая клавиша: на ПК ничего, действие Mac Utils.
        box.posted = []
        _ = send(tap, up(KeyCode.r, opt))
        _ = send(tap, flags(58, 0))
        let optShift = KeyMods([.option, .shift]).flags
        for stroke in [flags(58, opt), flags(56, optShift), down(KeyCode.h, optShift), up(KeyCode.h, optShift), flags(56, opt), flags(58, 0)] {
            XCTAssertFalse(send(tap, stroke).pass, "\(stroke)")
        }
        XCTAssertEqual(box.hotKeys, [37])
        XCTAssertEqual(box.posted, [])
        // ⌥ и щелчок мыши (⌥-щелчок на ПК; одиночный ⇧ больше не придерживается): ⌥, затем копия щелчка — своими событиями по порядку, исходный поглощён.
        XCTAssertFalse(send(tap, flags(58, opt)).pass)
        box.sequence = []
        let click = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: 10, y: 20), mouseButton: .left)!
        click.setIntegerValueField(.eventSourceUnixProcessID, value: 1)  // как с мыши: отправитель — не этот процесс
        XCTAssertFalse(tap.handle(type: .leftMouseDown, event: click))
        XCTAssertEqual(box.posted, [[flags(58, opt)]])
        XCTAssertEqual(box.sequence, ["клавиши", "мышь"], "⌥ раньше щелчка")
        XCTAssertEqual(box.events.first?.type, .leftMouseDown)
        XCTAssertEqual(box.events.first?.location, CGPoint(x: 10, y: 20))
        XCTAssertEqual(box.events.first?.getIntegerValueField(.eventSourceUserData), MoonlightKeys.marker, "копия — своя")
        XCTAssertEqual(tap.eventsInFlight, 2, "⌥ и копия щелчка в пути (через HID)")
        // Вернулись через перехват (HID) — дальше настоящие события снова как есть.
        XCTAssertTrue(tap.handle(type: .flagsChanged, event: MoonlightSystem.event(flags(58, opt), source: nil)!))
        XCTAssertTrue(tap.handle(type: .leftMouseDown, event: box.events[0]))
        XCTAssertEqual(tap.eventsInFlight, 0)
        XCTAssertTrue(send(tap, flags(58, 0)).pass)
        // Без придержанного — щелчок как есть, ничего не отправляется.
        XCTAssertTrue(tap.handle(type: .leftMouseDown, event: click))
        XCTAssertEqual(box.events.count, 1)
        // Автоповтор из системы (`keyboardEventAutorepeat`): ⌘Q держат — Alt+F4 один раз.
        box.posted = []
        _ = send(tap, cmdDown)
        _ = send(tap, down(KeyCode.q, cmd))
        for _ in 0..<4 { XCTAssertFalse(send(tap, repeated(KeyCode.q, cmd)).pass) }
        XCTAssertEqual(box.posted, [MoonlightShortcut.altF4])
    }

    @MainActor
    func testSessionTapGetsLoopHandlerAndStartIsLogged() {
        let hid = MoonlightKeysTap(level: .hid)
        var tripped = 0
        hid.onLoop = { tripped += 1 }
        let session = MoonlightKeysTap.sessionHotKeys(for: hid)
        session?.onLoop?()
        XCTAssertEqual(tripped, 1, "петля во втором перехвате снимает оба, как в основном")
        XCTAssertEqual(MoonlightKeysService.startLine(main: true, session: true),
                       "перехват запущен, второй (сеанс, горячие клавиши и ⌘Tab) запущен")
        XCTAssertEqual(MoonlightKeysService.startLine(main: true, session: false), "перехват запущен, второй (сеанс) НЕ запущен")
        XCTAssertEqual(MoonlightKeysService.startLine(main: false, session: nil), "перехват НЕ запущен, второго нет")
    }
}

/// ⌥⌘R → Win+R, ⌥⌘D → Win+D (⌘R/⌘D остаются Ctrl+R/Ctrl+D) и выключатели страницы «Клавиатура» в прототипе
/// (проверка 3576127: выключенная «⌘R → Ctrl+R» всё равно уходила как Ctrl+R — прототип не читал настройки).
@MainActor
final class MoonlightRunDesktopTests: XCTestCase {
    private let cmdOpt = KeyMods([.command, .option]).flags
    private let optDown = KeyStroke(.flags, KeyCode.leftOption, KeyMods.option.flags)
    private let cmdDown = KeyStroke(.flags, MoonlightKeys.keyLeftCommand, KeyMods.command.flags)

    private func sent(_ action: MoonlightKeyAction) -> [KeyStroke] {
        switch action {
        case .pass, .hotKey, .mac: return []
        case let .modify(out): return [out]
        case let .replace(list): return list
        }
    }

    private func contains(_ list: [KeyStroke], _ part: [KeyStroke]) -> Bool {
        list.count >= part.count && list.indices.contains { Array(list.dropFirst($0).prefix(part.count)) == part }
    }

    private func suite() -> UserDefaults {
        let name = "MoonlightRunDesktopTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testOptionCommandRAndDAreWinRAndWinD() {
        for optionFirst in [true, false] {
            for (code, expected) in [(KeyCode.r, MoonlightShortcut.winR), (KeyCode.d, MoonlightShortcut.winD)] {
                check(code, expected, optionFirst: optionFirst)
            }
        }
        XCTAssertEqual(MoonlightShortcut.winR.filter { $0.kind == .down }, [KeyStroke(.down, KeyCode.r, KeyMods.command.flags)])
        XCTAssertEqual(MoonlightShortcut.winD.filter { $0.kind == .down }, [KeyStroke(.down, KeyCode.d, KeyMods.command.flags)])
    }

    /// ⌥ и ⌘ в любом порядке, клавиша, её автоповтор, отпускания: на ПК — Win+клавиша один раз, без Alt и Ctrl.
    private func check(_ code: Int64, _ expected: [KeyStroke], optionFirst: Bool) {
        var machine = MoonlightKeysMachine()
        let tag = "⌥⌘ код \(code), \(optionFirst ? "⌥ первой" : "⌘ первой")"
        if optionFirst {
            XCTAssertEqual(machine.process(optDown, front: true, synthetic: false), .pass, tag)
            XCTAssertEqual(machine.process(KeyStroke(.flags, MoonlightKeys.keyLeftCommand, cmdOpt), front: true, synthetic: false),
                           .replace([]), "\(tag): ⌘ придержана — с ⌥⌘ начинается замена")
        } else {
            XCTAssertEqual(machine.process(cmdDown, front: true, synthetic: false), .replace([]), tag)
            _ = machine.process(KeyStroke(.flags, KeyCode.leftOption, cmdOpt), front: true, synthetic: false)
        }
        do {
            let out = sent(machine.process(KeyStroke(.down, code, cmdOpt), front: true, synthetic: false))
            XCTAssertTrue(contains(out, expected), "\(tag) → Win+клавиша: \(out)")
            XCTAssertEqual(out.first { $0.kind == .flags && $0.keyCode == KeyCode.leftOption }?.flags, 0, "Alt на ПК отпущен")
            XCTAssertFalse(out.contains { $0.kind == .down && KeyFlags.has($0.flags, KeyFlags.option) }, "не Win+Alt+клавиша")
            XCTAssertFalse(out.contains { KeyFlags.has($0.flags, KeyFlags.control) }, "без Ctrl")
            XCTAssertEqual(machine.process(KeyStroke(.down, code, cmdOpt, isRepeat: true), front: true, synthetic: false), .replace([]),
                           "автоповтор — один раз на нажатие")
            XCTAssertEqual(machine.process(KeyStroke(.up, code, cmdOpt), front: true, synthetic: false), .replace([]), "\(tag): отпускание поглощено")
            XCTAssertEqual(machine.process(KeyStroke(.flags, MoonlightKeys.keyLeftCommand, KeyMods.option.flags), front: true, synthetic: false),
                           .replace([]), "\(tag): ⌘ отпущена — Win больше не нажимается")
        }
    }

    /// ⌥⌘ + клавиша вне таблицы — как раньше: Win+Alt+клавиша на ПК (⌘ придержанная уходит перед клавишей).
    func testOptionCommandOtherKeyStillReachesPC() {
        var machine = MoonlightKeysMachine()
        _ = machine.process(optDown, front: true, synthetic: false)
        _ = machine.process(KeyStroke(.flags, MoonlightKeys.keyLeftCommand, cmdOpt), front: true, synthetic: false)
        let out = sent(machine.process(KeyStroke(.down, KeyCode.k, cmdOpt), front: true, synthetic: false))
        XCTAssertEqual(out.last, KeyStroke(.down, KeyCode.k, cmdOpt), "клавиша — как нажали")
        XCTAssertTrue(out.contains { $0.kind == .flags && $0.keyCode == MoonlightKeys.keyLeftCommand && KeyFlags.has($0.flags, KeyFlags.command) },
                      "Win нажата до клавиши")
        // Замены с ⌥⌘ выключены — ⌘ после ⌥ сразу на ПК, как до них.
        var off = MoonlightKeysMachine(enabled: MoonlightShortcut.defaultEnabled.subtracting(["run", "showDesktop"]))
        _ = off.process(optDown, front: true, synthetic: false)
        XCTAssertEqual(off.process(KeyStroke(.flags, MoonlightKeys.keyLeftCommand, cmdOpt), front: true, synthetic: false), .pass)
        XCTAssertEqual(off.process(KeyStroke(.down, KeyCode.r, cmdOpt), front: true, synthetic: false), .pass, "Win+Alt+R как есть")
    }

    func testCommandRAndDStayControl() {
        for code in [KeyCode.r, KeyCode.d] {
            var machine = MoonlightKeysMachine()
            _ = machine.process(cmdDown, front: true, synthetic: false)
            XCTAssertEqual(machine.process(KeyStroke(.down, code, KeyMods.command.flags), front: true, synthetic: false),
                           .modify(KeyStroke(.down, code, KeyMods.control.flags)), "⌘\(code) — по-прежнему Ctrl")
        }
    }

    func testRunAndDesktopRowsCanBeSwitchedOff() {
        for id in ["run", "showDesktop"] {
            XCTAssertTrue(MoonlightShortcut.defaultEnabled.contains(id))
            XCTAssertFalse(MoonlightShortcut.enabled(overrides: [id: false]).contains(id))
            XCTAssertEqual(MoonlightShortcut.all.first { $0.id == id }?.group, .system)
        }
    }

    /// Выключенная «⌘R → Ctrl+R»: ⌘ — это Win, и ⌘R уходит как Win+R в обоих режимах ⌘.
    func testDisabledReloadSendsWinR() {
        let enabled = MoonlightShortcut.enabled(overrides: ["reload": false])
        var hide = MoonlightKeysMachine(enabled: enabled, commandMode: .hide)
        XCTAssertEqual(hide.process(cmdDown, front: true, synthetic: false), .replace([]), "⌘ придержана")
        let out = sent(hide.process(KeyStroke(.down, KeyCode.r, KeyMods.command.flags), front: true, synthetic: false))
        XCTAssertEqual(out, [cmdDown, KeyStroke(.down, KeyCode.r, KeyMods.command.flags)], "Win нажата, затем R — Win+R")
        var pass = MoonlightKeysMachine(enabled: enabled, commandMode: .pass)
        XCTAssertEqual(pass.process(cmdDown, front: true, synthetic: false), .pass, "⌘ сразу — Win")
        XCTAssertEqual(pass.process(KeyStroke(.down, KeyCode.r, KeyMods.command.flags), front: true, synthetic: false), .pass,
                       "R с ⌘ — как есть, Win+R")
    }

    /// Сервис и прототип читают одни и те же сохранённые настройки страницы.
    func testServiceAndProbeReadPageSettings() {
        let defaults = suite()
        defaults.set(["reload": false], forKey: Pref.moonlightKeysOverrides)
        defaults.set("none", forKey: Pref.moonlightKeysQuit)
        XCTAssertEqual(MoonlightKeysService.savedOverrides(defaults), ["reload": false])
        XCTAssertFalse(MoonlightKeysService.savedQuitSendsAltF4(defaults))
        XCTAssertFalse(MoonlightShortcut.enabled(overrides: MoonlightKeysService.savedOverrides(defaults)).contains("reload"), "сервис")

        let probe = MoonlightKeysProbe(options: MoonlightProbeOptions(), defaults: defaults)
        XCTAssertFalse(probe.enabledShortcuts.contains("reload"), "прототип уважает выключенную ⌘R")
        XCTAssertTrue(probe.enabledShortcuts.contains("copy"))
        XCTAssertTrue(probe.enabledShortcuts.contains("snip"), "⇧⌘4 в прототипе включено, если его не выключали")
        XCTAssertFalse(probe.quitSendsAltF4, "⌘Q «Ничего» — и в прототипе")
        var machine = MoonlightKeysMachine(enabled: probe.enabledShortcuts)
        _ = machine.process(cmdDown, front: true, synthetic: false)
        XCTAssertEqual(sent(machine.process(KeyStroke(.down, KeyCode.r, KeyMods.command.flags), front: true, synthetic: false)),
                       [cmdDown, KeyStroke(.down, KeyCode.r, KeyMods.command.flags)], "в прототипе ⌘R → Win+R, не Ctrl+R")

        // Выключатель переключили, пока прототип идёт.
        probe.apply(overrides: ["snip": false], quitSendsAltF4: true)
        XCTAssertTrue(probe.enabledShortcuts.contains("reload"))
        XCTAssertFalse(probe.enabledShortcuts.contains("snip"))
        XCTAssertTrue(probe.quitSendsAltF4)
        XCTAssertEqual(MoonlightKeysProbe.settingsText(enabled: MoonlightKeysProbe.enabled(overrides: ["reload": false]), quitSendsAltF4: false),
                       "выключено: reload; ⌘Q — ничего")
    }
}

/// Удержание ⌥Tab в стриме гнало выбор окна на ПК: каждый автоповтор Tab уходил новым Alt+Tab.
/// ⌥ держится, каждое нажатие Tab — ровно один шаг; автоповтор не пересылается (⇧⌥Tab — так же назад).
final class MoonlightAltTabRepeatTests: XCTestCase {
    private let opt = KeyMods.option.flags
    private let optShift = KeyMods([.option, .shift]).flags

    private func run(_ strokes: [KeyStroke]) -> [KeyStroke] {
        var machine = MoonlightKeysMachine()
        var out: [KeyStroke] = []
        for stroke in strokes {
            switch machine.process(stroke, front: true, synthetic: false) {
            case .pass: out.append(stroke)
            case let .modify(event): out.append(event)
            case let .replace(list): out += list
            case .hotKey, .mac: break
            }
        }
        return out + machine.releaseHeldModifiers()
    }

    func testHeldTabIsOneStep() {
        for (flags, tag) in [(opt, "⌥Tab"), (optShift, "⇧⌥Tab")] {
            var input = [KeyStroke(.flags, KeyCode.leftOption, opt)]
            if flags == optShift { input.append(KeyStroke(.flags, 56, optShift)) }
            input.append(KeyStroke(.down, KeyCode.tab, flags))
            input += Array(repeating: KeyStroke(.down, KeyCode.tab, flags, isRepeat: true), count: 6)
            input.append(KeyStroke(.up, KeyCode.tab, flags))
            let out = run(input)
            let downs = out.filter { $0.kind == .down && $0.keyCode == KeyCode.tab }
            XCTAssertEqual(downs.count, 1, "\(tag): один шаг, автоповтор не ушёл: \(out)")
            XCTAssertTrue(downs.allSatisfy { KeyFlags.has($0.flags, KeyFlags.option) }, "\(tag): с Alt")
            XCTAssertEqual(downs.first.map { KeyFlags.has($0.flags, KeyFlags.shift) }, flags == optShift, "\(tag): ⇧ — назад")
            XCTAssertEqual(out.filter { $0.kind == .up && $0.keyCode == KeyCode.tab }.count, 1, "\(tag): отпускание Tab дошло")
        }
    }

    /// ⌥ не отпускают: каждое новое нажатие Tab — следующий шаг.
    func testEachPressWhileOptionHeldIsAStep() {
        var input = [KeyStroke(.flags, KeyCode.leftOption, opt)]
        for _ in 0..<3 {
            input += [KeyStroke(.down, KeyCode.tab, opt), KeyStroke(.down, KeyCode.tab, opt, isRepeat: true),
                      KeyStroke(.up, KeyCode.tab, opt)]
        }
        input.append(KeyStroke(.flags, KeyCode.leftOption, 0))
        let out = run(input)
        XCTAssertEqual(out.filter { $0.kind == .down && $0.keyCode == KeyCode.tab }.count, 3)
        let lastTab = out.lastIndex { $0.keyCode == KeyCode.tab } ?? 0
        XCTAssertFalse(out[..<lastTab].contains { $0.kind == .flags && $0.keyCode == KeyCode.leftOption && $0.flags == 0 },
                       "Alt не отпускается между шагами")
    }

    /// Проверка ca307e4: Tab на ПК не должен оставаться нажатым, пока держат палец, — Sunshine сам повторяет нажатую
    /// клавишу. Нажатие уходит тапом (down+up сразу), автоповторы и настоящее отпускание — поглощаются; ⌥ остаётся нажатой.
    func testTabIsNotHeldOnPCWhileFingerHoldsIt() {
        var machine = MoonlightKeysMachine()
        XCTAssertEqual(machine.process(KeyStroke(.flags, KeyCode.leftOption, opt), front: true, synthetic: false), .pass)
        let pressed = machine.process(KeyStroke(.down, KeyCode.tab, opt), front: true, synthetic: false)
        guard case let .replace(list) = pressed else { return XCTFail("\(pressed)") }
        XCTAssertEqual(list, [KeyStroke(.down, KeyCode.tab, opt), KeyStroke(.up, KeyCode.tab, opt)], "сразу отпущен — на ПК Tab не висит")
        for _ in 0..<5 {
            XCTAssertEqual(machine.process(KeyStroke(.down, KeyCode.tab, opt, isRepeat: true), front: true, synthetic: false), .replace([]))
        }
        XCTAssertEqual(machine.process(KeyStroke(.up, KeyCode.tab, opt), front: true, synthetic: false), .replace([]))
        XCTAssertFalse(list.contains { $0.kind == .flags }, "⌥ не трогаем — переключатель Windows остаётся открытым")
        // Выключенное правило — как было: Tab как есть (журнал: «пропущен»).
        var off = MoonlightKeysMachine(enabled: MoonlightShortcut.defaultEnabled.subtracting(["altTab"]))
        _ = off.process(KeyStroke(.flags, KeyCode.leftOption, opt), front: true, synthetic: false)
        let passed = off.process(KeyStroke(.down, KeyCode.tab, opt), front: true, synthetic: false)
        XCTAssertEqual(passed, .pass)
        XCTAssertEqual(MoonlightKeysService.altTabLine(KeyStroke(.down, KeyCode.tab, opt), pressed), "⌥Tab: шаг отправлен тапом")
        XCTAssertEqual(MoonlightKeysService.altTabLine(KeyStroke(.down, KeyCode.tab, opt, isRepeat: true), .replace([])), "⌥Tab: автоповтор поглощён")
        XCTAssertEqual(MoonlightKeysService.altTabLine(KeyStroke(.down, KeyCode.tab, opt), passed), "⌥Tab: пропущен (правило выкл)")
        XCTAssertEqual(MoonlightKeysService.altTabLine(KeyStroke(.down, KeyCode.tab, optShift), .replace([KeyStroke(.down, KeyCode.tab, optShift)])),
                       "⇧⌥Tab: шаг отправлен тапом")
        XCTAssertNil(MoonlightKeysService.altTabLine(KeyStroke(.up, KeyCode.tab, opt), .replace([])))
        XCTAssertNil(MoonlightKeysService.altTabLine(KeyStroke(.down, KeyCode.tab, KeyMods.command.flags), .mac(.appSwitcher)))
    }

    func testSelfTestCoversHeldTab() {
        let titles = MoonlightKeysSelfTest.cases(reserved: []).map(\.title)
        XCTAssertTrue(titles.contains { $0.hasPrefix("⌥Tab: Tab удержан") })
        XCTAssertTrue(titles.contains { $0.hasPrefix("⇧⌥Tab: Tab удержан") })
        XCTAssertTrue(titles.contains { $0.hasPrefix("⌘Tab: Tab удержан") })
        XCTAssertEqual(MoonlightKeysSelfTest.failures(reserved: []), [])
    }
}
