import AppKit
import SwiftUI
import XCTest
@testable import MUDock

/// Меню значков и корзины. Программы и корзина — подменные: настоящие не трогаем.
@MainActor
final class DockMenuTests: XCTestCase {
    private var sent: [String] = []
    private var concealed: [String?] = []

    private func control(running: String? = "a") -> DockAppControl {
        DockAppControl(own: 1, bundleID: { _ in running }, send: { [unowned self] in sent.append("\($0) \($1)") }, quitSelf: { [unowned self] in sent.append("self") })
    }

    private func item(_ pid: pid_t?, _ id: String? = "a", concealed: Bool = false) -> DockItem {
        DockItem(pid: pid, bundleID: id, name: "A", windows: [], isActive: false, isPinned: pid == nil, isConcealed: concealed)
    }

    func testAppActions() {
        let app = control()
        XCTAssertEqual(app.actions(for: item(7)), [.hide, .quit, .forceQuit])
        XCTAssertEqual(app.actions(for: item(7, "com.apple.finder")), [.hide], "Finder не завершаем")
        XCTAssertEqual(app.actions(for: item(1)), [.quit], "Mac Utils — свой обычный выход")
        XCTAssertEqual(app.actions(for: item(nil)), [], "закреплённая, но не запущена")
        XCTAssertEqual(app.actions(for: item(7, concealed: true)), [], "на «Скрытом экране»")
    }

    func testPerform() {
        let app = control()
        app.perform(.quit, item(7)); app.perform(.forceQuit, item(7)); app.perform(.hide, item(7))
        XCTAssertEqual(sent, ["quit 7", "forceQuit 7", "hide 7"])
        sent = []
        app.perform(.quit, item(1))
        XCTAssertEqual(sent, ["self"])
        sent = []
        app.perform(.forceQuit, item(1)); app.perform(.quit, item(7, "com.apple.finder")); app.perform(.quit, item(nil))
        control(running: "b").perform(.quit, item(7))
        control(running: nil).perform(.forceQuit, item(7))
        XCTAssertEqual(sent, [], "запрещённое и чужой процесс с тем же номером")
    }

    /// Без кода программы «nil == nil» ничего не доказывает: сверяем время запуска.
    func testAppWithoutBundleID() {
        let started = Date(timeIntervalSince1970: 1000)
        var app = control(running: nil), known = item(7, nil)
        app.launched = { _ in started }
        XCTAssertEqual(app.actions(for: known), [], "проверить нечем — не предлагаем")
        known.launched = started
        app.perform(.quit, known)
        XCTAssertEqual(sent, ["quit 7"])
        app.launched = { _ in started.addingTimeInterval(5) }
        app.perform(.quit, known)
        app.launched = { _ in nil }
        app.perform(.forceQuit, known)
        XCTAssertEqual(sent, ["quit 7"], "под тем же номером уже другой процесс")
    }

    // MARK: Само меню

    /// Меню, которое панель покажет по правому клику у левого края места `slot`; на экран ничего не выводится.
    private func menu(_ slot: DockSlot?, trash: DockTrashState = .full, isLive: Bool = false, pin: DockPinInfo? = nil) throws -> NSMenu? {
        var item = item(7)
        item.pin = pin
        let state = DockPanelState(displayID: 1, items: [item], isCovered: false, space: DockSpaceKey(uuid: "1", display: "D"), trash: trash, displayUUID: "D")
        let actions = DockPanelActions(hidesTips: isLive, icon: { _ in NSImage(size: NSSize(width: 44, height: 44)) },
                                       conceal: { [unowned self] in concealed.append($0.bundleID) }, app: control())
        let host = NSHostingView(rootView: DockPanelView(state: state, fit: (44, 1), actions: actions))
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // nil — край панели, мимо значков.
        let point = CGPoint(x: slot.map { DockMetrics.center($0, iconSize: 44, state: state, panel: host.frame).x } ?? 4, y: host.frame.midY)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = host.hitTest(point)?.menu(for: event) ?? host.menu(for: event)
        menu.map { $0.delegate?.menuNeedsUpdate?($0) }
        return menu
    }

    func testAppMenuItems() throws {
        let items = try XCTUnwrap(menu(.item(0))).items
        XCTAssertNotNil(items.first { $0.title == L("Скрыть") }, "\(items)")
        let quit = try XCTUnwrap(items.firstIndex { $0.title == L("Завершить") })
        XCTAssertEqual(items[quit + 1].title, L("Завершить принудительно"))
        if #available(macOS 15, *) {
            XCTAssertTrue(items[quit + 1].isAlternate, "видно только с ⌥")
            XCTAssertEqual(items[quit + 1].keyEquivalentModifierMask, .option)
        }
    }

    /// Правый клик и Control + клик по самой панели: меню открывает она, а не SwiftUI — на кнопке macOS 27 его теряет.
    func testPanelOpensMenuItself() throws {
        let state = DockPanelState(displayID: 1, items: [item(7), item(8, "b")], isCovered: false, space: DockSpaceKey(uuid: "1", display: "D"), trash: .full, displayUUID: "D")
        for isLive in [false, true] {
            let panel = DockPanel(), visible = CGRect(x: 0, y: 0, width: 800, height: 600)
            panel.update(state, visible: visible, actions: DockPanelActions(hidesTips: isLive, icon: { _ in NSImage() }, app: control()))
            panel.setShown(true)
            var log: [String] = []
            panel.onMenu = { log.append("closed") }
            panel.popUp = { menu, _, view in
                menu.delegate?.menuNeedsUpdate?(menu)
                log.append(menu.items.contains { $0.title == L("Скрыть") } ? "app" : menu.items.contains { $0.title == L("Очистить Корзину") } ? "trash" : "panel")
            }
            func click(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = [], x: CGFloat) throws -> [String] {
                log = []
                let at = panel.convertPoint(fromScreen: CGPoint(x: x, y: panel.dockFrame.midY))
                panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: 0, windowNumber: panel.windowNumber,
                                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
                return log
            }
            let size = DockMetrics.fit(state, visible: visible).iconSize
            func x(_ slot: DockSlot) -> CGFloat { DockMetrics.center(slot, iconSize: size, state: state, panel: panel.dockFrame).x }
            for (slot, menu) in [(DockSlot.item(0), "app"), (.item(1), "app"), (.trash, "trash")] {
                // Во время эфира меню нет, но превью правый клик всё равно убирает.
                XCTAssertEqual(try click(.rightMouseDown, x: x(slot)), isLive ? ["closed"] : ["closed", menu], "\(slot)")
                XCTAssertEqual(try click(.leftMouseDown, .control, x: x(slot)), isLive ? ["closed"] : ["closed", menu], "\(slot), Control")
            }
            XCTAssertEqual(try click(.rightMouseDown, x: panel.dockFrame.minX + 4), isLive ? ["closed"] : ["closed", "panel"])
            panel.orderOut(nil)
        }
    }

    private var pinTitles: [String] { [L("Закрепить на этом мониторе"), L("Закрепить на всех мониторах"), L("Закрепить в этом Space")] }

    /// Только пункты самой программы: общие настройки — в меню пустого места.
    func testAppMenuHasOnlyItsOwnItems() throws {
        let app = [L("Не показывать в Dock"), L("Скрыть"), L("Завершить"), L("Завершить принудительно")]
        func titles(_ pin: DockPinInfo?) throws -> [String] { try XCTUnwrap(menu(.item(0), pin: pin)).items.filter { !$0.isSeparatorItem }.map(\.title) }
        XCTAssertEqual(try titles(nil), pinTitles + app)
        let here = L("Открепить на этом мониторе"), all = L("Открепить на всех мониторах")
        XCTAssertEqual(try titles(DockPinInfo(scope: .everywhere)), pinTitles + [here, all] + app)
        XCTAssertEqual(try titles(DockPinInfo(scope: .display)), pinTitles + [here] + app)
        XCTAssertEqual(try titles(DockPinInfo(scope: .display, hasOthers: true)), pinTitles + [here, all] + app)
        XCTAssertEqual(try titles(DockPinInfo(scope: .space)), pinTitles + [L("Открепить в этом Space")] + app)
        XCTAssertEqual(try XCTUnwrap(menu(.trash)).items.filter { !$0.isSeparatorItem }.map(\.title), [L("Очистить Корзину")])
    }

    func testConcealItem() throws {
        let menu = try XCTUnwrap(menu(.item(0)))
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == L("Не показывать в Dock") }))
        XCTAssertEqual(concealed, ["a"])
        XCTAssertEqual(sent, [], "сама программа работает дальше")
    }

    func testEmptyPlaceKeepsPanelSettings() throws {
        let titles = try XCTUnwrap(menu(nil)).items.map(\.title)
        XCTAssertTrue(titles.contains(L("Настройки Dock…")), "\(titles)")
        XCTAssertFalse(titles.contains(L("Завершить")))
    }

    /// Показ зрителям включается и из меню пустого места; во время эфира меню нет — только в настройках.
    func testStreamSwitchInPanelMenu() throws {
        let title = L("Показывать Dock в трансляции")
        for isOn in [true, false] {
            var toggled = 0
            var actions = DockPanelActions(icon: { _ in NSImage() })
            actions.onStream = DockSwitch(isOn: isOn) { toggled += 1 }
            let host = NSHostingView(rootView: DockPanelView(state: DockPanelState(displayID: 1, items: [], isCovered: false), fit: (44, 0), actions: actions))
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let point = CGPoint(x: 4, y: host.bounds.midY)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            let menu = try XCTUnwrap(host.hitTest(point)?.menu(for: event) ?? host.menu(for: event))
            menu.delegate?.menuNeedsUpdate?(menu)
            let index = try XCTUnwrap(menu.items.firstIndex { $0.title == title })
            XCTAssertEqual(menu.items[index].state == .on, isOn)
            menu.performActionForItem(at: index)
            XCTAssertEqual(toggled, 1)
        }
    }

    func testCheckmarkShowsCurrentState() throws {
        for (index, scope) in [DockPinScope.display, .everywhere, .space].enumerated() {
            let items = try XCTUnwrap(menu(.item(0), pin: DockPinInfo(scope: scope))).items
            XCTAssertEqual(pinTitles.map { title in items.first { $0.title == title }?.state == .on }, (0..<3).map { $0 == index }, "\(scope)")
        }
    }

    func testTrashMenuItem() throws {
        func item(_ state: DockTrashState) throws -> NSMenuItem? { try XCTUnwrap(menu(.trash, trash: state)).items.first { $0.title == L("Очистить Корзину") } }
        XCTAssertEqual(try item(.full)?.isEnabled, true)
        XCTAssertEqual(try item(.empty)?.isEnabled, false)
    }

    func testNoMenuWhileLive() throws {
        for slot in [DockSlot.item(0), .trash] { XCTAssertEqual(try menu(slot, isLive: true)?.items.count ?? 0, 0) }
    }

    // MARK: Очистка корзины

    private func run(state: DockTrashState = .full, live: Bool = false, agree: Bool = true, permission: DockTrashEmptier.Permission = .granted,
                     works: Bool = true) async -> [String] {
        var log: [String] = []
        let emptier = DockTrashEmptier(access: .init(ask: { question, _ in log.append("\(question)"); return agree },
                                                     permission: { log.append("permission"); return permission },
                                                     empty: { log.append("empty"); return works },
                                                     openSettings: { log.append("settings") }, failed: { log.append("failed") }))
        await emptier.run(state: { state }, isLive: { live })
        return log
    }

    func testEmptying() async {
        var log = await run()
        XCTAssertEqual(log, ["confirm", "permission", "empty"], "разрешение — только после согласия")
        log = await run(agree: false)
        XCTAssertEqual(log, ["confirm"])
        log = await run(state: .empty)
        XCTAssertEqual(log, [])
        log = await run(live: true)
        XCTAssertEqual(log, [], "вопрос увидели бы зрители")
        log = await run(permission: .denied)
        XCTAssertEqual(log, ["confirm", "permission", "denied", "settings"])
        log = await run(permission: .unavailable)
        XCTAssertEqual(log, ["confirm", "permission", "failed"])
        log = await run(works: false)
        XCTAssertEqual(log, ["confirm", "permission", "empty", "failed"])
    }

    /// Окно вопроса известно, пока оно открыто: по нему трансляция его прячет.
    func testQuestionWindowIsKnownWhileOpen() async {
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        var emptier: DockTrashEmptier!, seen: NSWindow?
        emptier = DockTrashEmptier(access: .init(ask: { _, opened in opened(window); seen = emptier.window; return false },
                                                 permission: { .granted }, empty: { true }, openSettings: {}, failed: {}))
        await emptier.run(state: { .full }, isLive: { false })
        XCTAssertTrue(seen === window)
        XCTAssertNil(emptier.window)
    }

    func testCodes() {
        XCTAssertEqual(DockTrashEmptier.permission(0), .granted)
        XCTAssertEqual(DockTrashEmptier.permission(-1743), .denied)
        XCTAssertEqual(DockTrashEmptier.permission(-1744), .denied)
        XCTAssertEqual(DockTrashEmptier.permission(-600), .unavailable)
        XCTAssertEqual([0, -1712, -128, -1743, -10000].map(DockTrashEmptier.isAccepted), [true, true, true, false, false])
    }

    /// Под тестами настоящие действия выключены.
    func testSystemAccessIsInertUnderTests() async {
        let access = DockTrashEmptier.Access.system
        XCTAssertFalse(access.ask(.confirm) { _ in })
        let permission = await access.permission(), emptied = await access.empty()
        XCTAssertEqual(permission, .unavailable)
        XCTAssertFalse(emptied)
    }
}
