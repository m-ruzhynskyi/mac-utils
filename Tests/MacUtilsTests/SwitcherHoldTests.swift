import CoreGraphics
import XCTest
@testable import MUAppSwitcher

/// Переключатель с ⌘ после ⌘Tab из Moonlight (`showHoldingCommand`) и ⌥Tab, который остаётся стриму (ревью #239).
@MainActor
final class SwitcherHoldTests: XCTestCase {
    func testCommandHoldFromMoonlightCommitsOnCommandRelease() {
        var hold = SwitcherHold(modifier: .maskAlternate)
        XCTAssertEqual(hold.held, .maskAlternate)
        hold.holdCommand()
        XCTAssertEqual(hold.held, .maskCommand, "⌘Tab из Moonlight — держат ⌘, хотя в настройках ⌥")
        XCTAssertFalse(hold.commits(flags: .maskCommand), "⌘ держат — Tab дальше, выбора нет")
        XCTAssertFalse(hold.commits(flags: [.maskCommand, .maskShift]), "⇧ — обратно, выбора нет")
        XCTAssertTrue(hold.commits(flags: []), "⌘ отпустили — выбрано")
        XCTAssertTrue(hold.commits(flags: .maskAlternate), "⌥ вместо ⌘ — тоже выбор: держат не тот")
        hold.end()
        XCTAssertEqual(hold.held, .maskAlternate, "после выбора или отмены — снова модификатор из настроек")
        XCTAssertTrue(hold.commits(flags: .maskCommand))
        XCTAssertFalse(hold.commits(flags: .maskAlternate))
    }

    func testWhatOpensTheSwitcher() {
        let option = SwitcherHold(modifier: .maskAlternate)
        XCTAssertTrue(option.opens(key: 48, flags: .maskAlternate))
        XCTAssertTrue(option.opens(key: 48, flags: [.maskAlternate, .maskShift]), "⇧ — в обратную сторону")
        XCTAssertFalse(option.opens(key: 48, flags: [.maskAlternate, .maskCommand]))
        XCTAssertFalse(option.opens(key: 48, flags: .maskCommand))
        XCTAssertFalse(option.opens(key: 49, flags: .maskAlternate))
        let command = SwitcherHold(modifier: .maskCommand)
        XCTAssertTrue(command.opens(key: 48, flags: .maskCommand))
        XCTAssertFalse(command.opens(key: 48, flags: .maskAlternate))
    }

    func testOptionTabStaysWithMoonlightWithoutExclusion() {
        XCTAssertFalse(SwitcherHold.leavesTabToFront(excluded: false, keepsTab: false))
        XCTAssertTrue(SwitcherHold.leavesTabToFront(excluded: false, keepsTab: true),
                      "Moonlight впереди, его убрали из исключений — ⌥Tab всё равно Alt+Tab на ПК")
        XCTAssertTrue(SwitcherHold.leavesTabToFront(excluded: true, keepsTab: false))
    }

    /// Удержание ⌘Tab не гонит выбор: шаг — только на настоящее нажатие Tab; стрелки повторяются.
    func testTabStepsOncePerPress() {
        XCTAssertEqual(SwitcherHold.step(key: AppSwitcher.Key.tab, shift: false, isRepeat: false), 1)
        XCTAssertEqual(SwitcherHold.step(key: AppSwitcher.Key.tab, shift: true, isRepeat: false), -1)
        XCTAssertEqual(SwitcherHold.step(key: AppSwitcher.Key.tab, shift: false, isRepeat: true), 0)
        XCTAssertEqual(SwitcherHold.step(key: AppSwitcher.Key.tab, shift: true, isRepeat: true), 0)
        XCTAssertEqual(SwitcherHold.step(key: AppSwitcher.Key.left, shift: false, isRepeat: true), -1)
        XCTAssertEqual(SwitcherHold.step(key: AppSwitcher.Key.right, shift: false, isRepeat: true), 1)
        XCTAssertNil(SwitcherHold.step(key: AppSwitcher.Key.escape, shift: false, isRepeat: false))
    }
}
