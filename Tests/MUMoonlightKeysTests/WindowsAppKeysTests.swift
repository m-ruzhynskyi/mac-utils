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
        for id in ["copy", "paste", "cut", "undo", "selectAll", "find", "close", "quit", "lock", "altTab", "appSwitch", "snip"] {
            XCTAssertFalse(ids.contains(id), id)
        }
        for id in ["save", "new", "newTab", "print", "redo", "lineStart", "lineEnd", "docStart", "docEnd", "wordLeft", "wordRight",
                   "deleteWord", "deleteLine", "run", "showDesktop"] {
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
    }

    func testWantedRules() {
        XCTAssertTrue(WindowsAppKeysService.wanted(enabled: true, accessibility: true, testing: false, loopTripped: false))
        XCTAssertFalse(WindowsAppKeysService.wanted(enabled: true, accessibility: true, testing: true, loopTripped: false))
        XCTAssertFalse(WindowsAppKeysService.wanted(enabled: false, accessibility: true, testing: false, loopTripped: false))
        XCTAssertFalse(WindowsAppKeysService.wanted(enabled: true, accessibility: false, testing: false, loopTripped: false))
    }
}
