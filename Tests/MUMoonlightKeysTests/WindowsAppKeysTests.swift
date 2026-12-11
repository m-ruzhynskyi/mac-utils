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
        for id in ["copy", "paste", "cut", "undo", "selectAll", "find", "close", "quit", "lock", "altTab", "snip"] {
            XCTAssertFalse(ids.contains(id), id)
        }
        for id in ["save", "new", "newTab", "print", "redo", "lineStart", "lineEnd", "docStart", "docEnd", "wordLeft", "wordRight",
                   "deleteWord", "deleteLine", "run", "showDesktop", "appSwitch"] {
            XCTAssertTrue(ids.contains(id), id)
        }
        XCTAssertTrue(WindowsAppKeys.untouched.isSubset(of: Set(MoonlightShortcut.all.map(\.id))), "незнакомых id нет")
    }

    func testCommandCGoesToWindowsAppAsIs() {
        var machine = WindowsAppKeys.machine()
        let actions = chord(KeyCode.c, cmd, machine: &machine)
        XCTAssertEqual(actions[0], .replace([]), "⌘ придержана до следующей клавиши")
        XCTAssertEqual(actions[1], .replace([cmdDown, KeyStroke(.down, KeyCode.c, cmd)]), "⌘C — как есть: Windows App переведёт сам")
    }

    func testCommandSAndArrowsAreReplaced() {
        var machine = WindowsAppKeys.machine()
        XCTAssertEqual(chord(KeyCode.s, cmd, machine: &machine)[1], .modify(KeyStroke(.down, KeyCode.s, KeyMods.control.flags)))
        XCTAssertEqual(chord(KeyCode.left, cmd, machine: &machine)[1], .modify(KeyStroke(.down, KeyCode.home, 0)))
        XCTAssertEqual(chord(KeyCode.left, cmd, machine: &machine)[3], .replace([]), "⌘ после замены — Win на ПК не уходит")
    }

    func testOtherAppFrontPassesEverything() {
        var machine = WindowsAppKeys.machine()
        XCTAssertEqual(machine.process(cmdDown, front: false, synthetic: false), .pass)
        XCTAssertEqual(machine.process(KeyStroke(.down, KeyCode.s, cmd), front: false, synthetic: false), .pass)
    }

    func testMoonlightTableUnchanged() {
        XCTAssertEqual(MoonlightKeysMachine().table, MoonlightShortcut.all)
    }

    func testWantedRules() {
        XCTAssertTrue(WindowsAppKeysService.wanted(enabled: true, accessibility: true, testing: false, loopTripped: false))
        XCTAssertFalse(WindowsAppKeysService.wanted(enabled: true, accessibility: true, testing: true, loopTripped: false))
        XCTAssertFalse(WindowsAppKeysService.wanted(enabled: false, accessibility: true, testing: false, loopTripped: false))
        XCTAssertFalse(WindowsAppKeysService.wanted(enabled: true, accessibility: false, testing: false, loopTripped: false))
    }
}
