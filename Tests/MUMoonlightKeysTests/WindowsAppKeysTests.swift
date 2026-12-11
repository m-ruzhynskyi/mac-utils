import CoreGraphics
import MUCore
@testable import MUMoonlightKeys
import XCTest

/// Клавиатура Mac в Windows App (этап ④): урезанная таблица поверх родных настроек Windows App.
final class WindowsAppKeysTests: XCTestCase {
    private let cmd = KeyMods.command.flags
    private let cmdDown = KeyStroke(.flags, MoonlightKeys.keyLeftCommand, KeyMods.command.flags)
    private let cmdUp = KeyStroke(.flags, MoonlightKeys.keyLeftCommand, 0)

    private func chord(_ code: Int64, _ flags: UInt64, machine: inout MoonlightKeysMachine) -> [MoonlightKeyAction] {
        [machine.process(cmdDown, front: true, synthetic: false),
         machine.process(KeyStroke(.down, code, flags), front: true, synthetic: false),
         machine.process(KeyStroke(.up, code, flags), front: true, synthetic: false),
         machine.process(cmdUp, front: true, synthetic: false)]
    }

    func testTableLeavesWhatWindowsAppDoesItself() {
        let ids = Set(WindowsAppKeys.table.map(\.id))
        for id in ["copy", "paste", "cut", "undo", "selectAll", "find", "lock", "altTab", "appSwitch", "snip"] {
            XCTAssertFalse(ids.contains(id), id)
        }
        for id in ["save", "new", "newTab", "close", "quit", "print", "redo", "lineStart", "lineEnd", "docStart", "docEnd", "wordLeft",
                   "wordRight", "deleteWord", "deleteLine", "run", "showDesktop"] {
            XCTAssertTrue(ids.contains(id), id)
        }
        XCTAssertTrue(WindowsAppKeys.untouched.isSubset(of: Set(MoonlightShortcut.all.map(\.id))), "незнакомых id нет")
    }

    func testCommandCGoesToWindowsAppAsIs() {
        var machine = WindowsAppKeys.machine()
        let actions = chord(KeyCode.c, cmd, machine: &machine)
        XCTAssertEqual(actions, [.pass, .pass, .pass, .pass], "⌘ не придерживается, ⌘C — как есть: Windows App переведёт сам")
        XCTAssertEqual(chord(KeyCode.tab, cmd, machine: &machine), [.pass, .pass, .pass, .pass], "⌘Tab — системный переключатель Mac")
    }

    func testCommandSAndArrowsAreReplaced() {
        var machine = WindowsAppKeys.machine()
        XCTAssertEqual(chord(KeyCode.s, cmd, machine: &machine)[1], .modify(KeyStroke(.down, KeyCode.s, KeyMods.control.flags)))
        XCTAssertEqual(chord(KeyCode.left, cmd, machine: &machine)[1], .modify(KeyStroke(.down, KeyCode.home, 0)))
        XCTAssertEqual(chord(KeyCode.left, cmd, machine: &machine)[3], .pass, "⌘ — как есть, решает Windows App")
    }

    /// ⌘W в окне сеанса — Ctrl+W на ПК (вкладка или окно там), а не «закрыть окно» Windows App: до Windows App доходит
    /// только W с Ctrl, меню ⌘W не срабатывает. ⌘ — как есть (нажатие и отпускание): своих событий ⌘ нет, ничего не залипнет.
    func testCommandWClosesTabOnPC() {
        var machine = WindowsAppKeys.machine()
        let ctrl = KeyMods.control.flags
        XCTAssertEqual(chord(KeyCode.w, cmd, machine: &machine), [
            .pass, .modify(KeyStroke(.down, KeyCode.w, ctrl)), .modify(KeyStroke(.up, KeyCode.w, ctrl)), .pass,
        ])
    }

    /// ⌘Q в окне сеанса — Alt+F4 на ПК: новые события F4 с ⌥ во флагах, без своих нажатий ⌥ и ⌘ — учёт модификаторов
    /// в Windows App не сбивается. Один раз на нажатие: автоповтор и отпускание Q поглощаются.
    func testCommandQSendsAltF4OncePerPress() {
        var machine = WindowsAppKeys.machine()
        let f4 = WindowsAppKeys.altF4KeyOnly
        XCTAssertEqual(f4.map(\.kind), [.down, .up])
        XCTAssertTrue(f4.allSatisfy { $0.keyCode == KeyCode.f4 && $0.flags & KeyFlags.commandBits == 0 && KeyFlags.has($0.flags, KeyFlags.option) },
                      "только F4 с ⌥, без ⌘ и без flagsChanged")
        XCTAssertEqual(machine.process(cmdDown, front: true, synthetic: false), .pass)
        XCTAssertEqual(machine.process(KeyStroke(.down, KeyCode.q, cmd), front: true, synthetic: false), .replace(f4))
        for _ in 0..<3 {
            XCTAssertEqual(machine.process(KeyStroke(.down, KeyCode.q, cmd, isRepeat: true), front: true, synthetic: false), .replace([]),
                           "удержанный ⌘Q не закрывает программы ПК одну за другой")
        }
        XCTAssertEqual(machine.process(KeyStroke(.up, KeyCode.q, cmd), front: true, synthetic: false), .replace([]))
        XCTAssertEqual(machine.process(cmdUp, front: true, synthetic: false), .pass)
        // Следующее нажатие — снова Alt+F4.
        XCTAssertEqual(chord(KeyCode.q, cmd, machine: &machine)[1], .replace(f4))
    }

    /// Другие сочетания с W и Q — как раньше: модификаторы совпадают точно.
    func testOtherWAndQChordsUntouched() {
        var machine = WindowsAppKeys.machine()
        for flags in [KeyMods([.command, .shift]).flags, KeyMods([.command, .option]).flags] {
            XCTAssertEqual(chord(KeyCode.w, flags, machine: &machine), [.pass, .pass, .pass, .pass], "⇧⌘W, ⌥⌘W")
        }
        XCTAssertEqual(chord(KeyCode.q, KeyMods([.command, .control]).flags, machine: &machine)[1], .pass, "⌃⌘Q — блокировка Mac")
        XCTAssertEqual(chord(KeyCode.tab, cmd, machine: &machine), [.pass, .pass, .pass, .pass], "⌘Tab — переключатель Mac")
    }

    /// Вне окна сеанса (Connection Center, настройки: `WindowsAppFront.pid` = nil) ⌘W и ⌘Q — команды самого Windows App.
    func testCommandWAndQOutsideSessionStayWithWindowsApp() {
        var machine = WindowsAppKeys.machine()
        for code in [KeyCode.w, KeyCode.q] {
            XCTAssertEqual(machine.process(cmdDown, front: false, synthetic: false), .pass)
            XCTAssertEqual(machine.process(KeyStroke(.down, code, cmd), front: false, synthetic: false), .pass)
            XCTAssertEqual(machine.process(KeyStroke(.up, code, cmd), front: false, synthetic: false), .pass)
            XCTAssertEqual(machine.process(cmdUp, front: false, synthetic: false), .pass)
        }
    }

    func testOtherAppFrontPassesEverything() {
        var machine = WindowsAppKeys.machine()
        XCTAssertEqual(machine.process(cmdDown, front: false, synthetic: false), .pass)
        XCTAssertEqual(machine.process(KeyStroke(.down, KeyCode.s, cmd), front: false, synthetic: false), .pass)
    }

    func testOnlySessionWindow() {
        XCTAssertTrue(WindowsAppKeys.isSessionWindow(title: "Мини-ПК", appName: "Windows App"))
        XCTAssertFalse(WindowsAppKeys.isSessionWindow(title: "Windows App", appName: "Windows App"), "Connection Center")
        XCTAssertFalse(WindowsAppKeys.isSessionWindow(title: "Settings", appName: "Windows App"))
        XCTAssertFalse(WindowsAppKeys.isSessionWindow(title: nil, appName: "Windows App"), "окно не прочитать — без замен")
        XCTAssertFalse(WindowsAppKeys.isSessionWindow(title: " ", appName: "Windows App"))
    }

    func testMoonlightTableUnchanged() {
        XCTAssertEqual(MoonlightKeysMachine().table, MoonlightShortcut.all)
        // ⌘Q у Moonlight — прежний `.block` (Alt+F4 своими нажатиями ⌥, Moonlight не закрывается).
        XCTAssertEqual(MoonlightShortcut.all.first { $0.id == "quit" }?.output, .block)
        XCTAssertEqual(MoonlightShortcut.all.filter { $0.id == "quit" }.count, 1)
        XCTAssertEqual(WindowsAppKeys.table.filter { $0.id == "quit" }, [WindowsAppKeys.quitToPC], "одна строка ⌘Q в Windows App")
    }

    func testWantedRules() {
        XCTAssertTrue(WindowsAppKeysService.wanted(enabled: true, accessibility: true, testing: false, loopTripped: false))
        XCTAssertFalse(WindowsAppKeysService.wanted(enabled: true, accessibility: true, testing: true, loopTripped: false))
        XCTAssertFalse(WindowsAppKeysService.wanted(enabled: false, accessibility: true, testing: false, loopTripped: false))
        XCTAssertFalse(WindowsAppKeysService.wanted(enabled: true, accessibility: false, testing: false, loopTripped: false))
    }
}
