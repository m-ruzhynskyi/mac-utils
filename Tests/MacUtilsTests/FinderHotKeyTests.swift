import Carbon.HIToolbox
import XCTest
@testable import MacUtils
@testable import MUCore

/// ⌘E — «Открыть Finder». Настоящий Finder и настоящие сочетания системы не трогаются: всё подменено.
@MainActor
final class FinderHotKeyTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""
    private var center: HotKeyCenter!
    private var asked: [LayoutHotKey] = []
    private let commandE = LayoutHotKey(keyCode: kVK_ANSI_E, modifiers: cmdKey)
    private let other = LayoutHotKey(keyCode: kVK_ANSI_E, modifiers: cmdKey | shiftKey | controlKey)

    override func setUp() async throws {
        suite = "FinderHotKeyTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        center = HotKeyCenter()
        // Система «отказывает»: настоящее сочетание не занимается, а что просили — записано.
        asked = []
        center.carbonRegister = { [unowned self] combo, _ in asked.append(combo); return (OSStatus(eventHotKeyExistsErr), nil) }
        let defaults = self.defaults!
        center.resolver = { HotKeyRegistry.resolve(id: $0, requested: $1, defaults: defaults) }
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        AppAction.interceptor = nil
    }

    private func sync() { FinderOpener.syncHotKey(center: center, defaults: defaults) }

    func testOnByDefaultWithCommandE() {
        sync()
        XCTAssertEqual(asked, [commandE])
    }

    func testSwitchedOffIsNotRequestedAndFreesTheShortcut() {
        defaults.set(false, forKey: Pref.finderHotKey)
        sync()
        XCTAssertFalse(center.isRequested(id: HotKeyID.openFinder))
        XCTAssertFalse(HotKeyRegistry.entries(defaults: defaults).contains { $0.combo == commandE }, "⌘E можно отдать другому")
    }

    func testCustomShortcutIsUsed() {
        HotKeyRegistry.setCombo(other, for: .openFinder, defaults: defaults)
        sync()
        XCTAssertEqual(asked, [other])
    }

    /// Человек раньше отдал ⌘E другому действию: после обновления его клавиша работает как прежде.
    func testYieldsToUsersOwnCommandE() {
        HotKeyRegistry.setCombo(commandE, for: .shareBar, defaults: defaults)
        XCTAssertEqual(HotKeyRegistry.yieldsTo(.openFinder, defaults: defaults), .shareBar)
        sync()
        XCTAssertFalse(center.isRequested(id: HotKeyID.openFinder))
        HotKeyRegistry.setCombo(other, for: .openFinder, defaults: defaults)
        XCTAssertNil(HotKeyRegistry.yieldsTo(.openFinder, defaults: defaults))
        sync()
        XCTAssertEqual(asked, [other])
    }

    func testWarnsAboutWhatCommandECovers() {
        XCTAssertEqual(HotKeyConflicts.system(commandE), "поиск выделенного и экспорт в программах, «Извлечь» в Finder")
    }

    func testActionRunsForHotKey() {
        var ran: [AppAction] = []
        AppAction.interceptor = { ran.append($0) }
        AppAction(hotKey: .openFinder).run()
        XCTAssertEqual(ran, [.openFinder])
    }

    /// Окно создаётся один раз, пока Finder не ответил; отказ — домашняя папка и понятное сообщение.
    func testOpenIgnoresRepeatsAndFallsBackOnRefusal() async throws {
        let saved = (FinderOpener.newWindow, FinderOpener.openHome, FinderOpener.showError)
        defer { (FinderOpener.newWindow, FinderOpener.openHome, FinderOpener.showError) = saved }
        nonisolated(unsafe) var made = 0
        var home = 0, errors: [String] = []
        FinderOpener.openHome = { home += 1 }
        FinderOpener.showError = { errors.append($0) }
        func wait() async throws { for _ in 0..<200 where FinderOpener.isBusy { try await Task.sleep(for: .milliseconds(10)) } }

        FinderOpener.newWindow = { made += 1; return nil }
        FinderOpener.open(); FinderOpener.open()
        try await wait()
        XCTAssertEqual(made, 1)
        XCTAssertEqual(home, 0)
        XCTAssertEqual(errors, [])

        FinderOpener.newWindow = { "нет разрешения" }
        FinderOpener.open()
        try await wait()
        XCTAssertEqual(home, 1)
        XCTAssertEqual(errors, ["нет разрешения"])
    }
}
