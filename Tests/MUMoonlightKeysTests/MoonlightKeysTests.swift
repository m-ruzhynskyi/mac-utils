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
        XCTAssertEqual(MoonlightProbeOptions.parse(["--moonlight-keys-probe"])?.control, .press)
        XCTAssertEqual(MoonlightProbeOptions.parse(["--moonlight-keys-probe", "--moonlight-keys-ctrl=flags"])?.control, .flags)
    }

    // MARK: Функция: выключатели, ⌘Q, самопроверка, снимок для ПК

    func testOverridesTurnShortcutsOffAndOn() {
        let enabled = MoonlightShortcut.enabled(overrides: ["copy": false, "unknown": true])
        XCTAssertFalse(enabled.contains("copy"))
        XCTAssertTrue(enabled.contains("paste"))
        XCTAssertEqual(MoonlightShortcut.enabled(overrides: [:]), MoonlightShortcut.defaultEnabled)
        XCTAssertEqual(MoonlightShortcut.all.count, 36, "вся утверждённая таблица")
    }

    func testQuitSendsAltF4WhenChosen() {
        var machine = MoonlightKeysMachine()
        machine.quitSendsAltF4 = true
        XCTAssertEqual(chord(KeyCode.q, cmd, machine: &machine)[1], .replace(MoonlightShortcut.altF4))
        XCTAssertEqual(MoonlightShortcut.altF4, [KeyStroke(.down, KeyCode.f4, KeyMods.option.flags), KeyStroke(.up, KeyCode.f4, KeyMods.option.flags)])
    }

    func testSelfTestTableHasEveryShortcutWithoutSystem() {
        XCTAssertEqual(MoonlightKeysSelfTest.failures(reserved: [screenshot]), [], "вся таблица в обоих режимах Ctrl")
        let lines = MoonlightKeysSelfTest.lines(reserved: [screenshot], control: .press)
        XCTAssertEqual(lines.count, MoonlightShortcut.all.count + 4)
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
        XCTAssertEqual(MoonlightScreenshot.delivered(image, moonlightWasFront: true, sink: nil),
                       "Скопировано на Mac. На ПК — после связи с Mac Utils Share")
        let sink = FakeSink()
        XCTAssertEqual(MoonlightScreenshot.delivered(image, moonlightWasFront: true, sink: sink),
                       "Скопировано на Mac. На ПК — после связи с Mac Utils Share", "связи нет — на ПК не отправляем")
        sink.needsUpdate = true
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
        XCTAssertEqual(base.shot, .pass)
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
        XCTAssertEqual(printed.last, "самопроверка: всё верно (\(MoonlightShortcut.all.count) замен, оба режима Ctrl)")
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
                       "перехват hid, Ctrl press, свои события hid, ⌘ hide, скриншот pass")
    }
}
