@testable import MURemoteConnections
import XCTest

/// Ctrl+Alt+Del — пунктом меню самой программы и только в окно своего подключения. Окна выдуманы.
@MainActor
final class CtrlAltDelTests: XCTestCase {
    private let pid: Int32 = 70
    private var ax = FakeAX()
    private var launcher = FakeLauncher()
    private var clock = FakeClock()
    private var logger = RecordingLogger()
    private var button = FakeNode("AXPopUpButton")
    private var sent = 0
    private var closed = 0

    private final class NoKeys: SessionKeyboard {
        var modifiersHeld: Bool { false }
        var capsLockOn: Bool { false }
        func press(_ key: SessionKey, to pid: Int32) { XCTFail("клавиши не нажимаются") }
        func pressReturn(to pid: Int32) { XCTFail("клавиши не нажимаются") }
    }

    /// Окно сеанса: удалённый экран и кнопка меню; `item` — пункт, который появляется в открытом меню.
    private func show(_ program: RemoteProgram, item: String?, title: String = "123 456 789", enabled: Bool = true) {
        ax = FakeAX(); launcher = FakeLauncher(); sent = 0; closed = 0
        launcher.launch(program, pid: pid)
        launcher.frontmostProcess = pid
        let screen = FakeNode("AXGroup")
        switch program {
        case .anyDesk:
            button = FakeNode("AXPopUpButton")
            button.identifier = "ad.toolbar.actions"
        case .teamViewer:
            button = FakeNode("AXButton", children: [FakeNode("AXStaticText", label: "Действия")])
        }
        let window = FakeNode("AXWindow", subrole: "AXStandardWindow", label: title, children: [screen, FakeNode("AXToolbar", children: [button])])
        button.onPress = { [unowned self] in
            var kids = [FakeNode("AXMenuItem", label: "Заблокировать")]
            if let item {
                let node = FakeNode("AXMenuItem", label: item)
                node.isEnabled = enabled
                node.onPress = { [unowned self] in sent += 1 }
                kids.append(node)
            }
            let menu = FakeNode("AXMenu", children: kids)
            menu.onCancel = { [unowned self] in closed += 1 }
            button.kids.append(menu)
        }
        ax.show(window, pid: pid)
        ax.focusedWindows[pid] = window
        ax.focused[pid] = screen
    }

    private func send(_ program: RemoteProgram, confirmed: Bool = false, stillAsked: (() async -> Bool)? = nil) async -> AdminPasswordFailure? {
        let record = ConnectionRecord(sourceRow: 2, name: "Север", id: "123456789", program: program)
        let other = ConnectionRecord(sourceRow: 3, name: "Склад", id: "987654321", program: program)
        let typer = AdminPasswordTyper(ax: ax, launcher: launcher, keyboard: NoKeys(), clock: clock, logger: logger)
        guard case .success(let session) = typer.frontSession() else { return .noSession }
        return await typer.sendCtrlAltDel(into: session, record: record, among: [record, other], labels: .builtIn(program),
                                          confirmed: confirmed, stillAsked: stillAsked)
    }

    func testSendsWithProgramsOwnMenu() async {
        for (program, item) in [(RemoteProgram.anyDesk, "Ctrl + Alt + Del"), (.anyDesk, "Send Ctrl+Alt+Del"),
                                (.teamViewer, "Отправить Ctrl + Alt + Del"), (.teamViewer, "Надіслати Ctrl + Alt + Del")] {
            show(program, item: item)
            let failure = await send(program)
            XCTAssertNil(failure, item)
            XCTAssertEqual(sent, 1, item)
        }
        XCTAssertTrue(logger.events.contains { if case .ctrlAltDel(result: "sent", _) = $0 { return true }; return false })
    }

    func testMenuBarItemNeedsNoToolbar() async {
        show(.anyDesk, item: nil)
        let item = FakeNode("AXMenuItem", label: "Ctrl + Alt + Del")
        item.onPress = { [unowned self] in sent += 1 }
        ax.menuBars[pid] = FakeNode("AXMenuBar", children: [FakeNode("AXMenuBarItem", children: [FakeNode("AXMenu", children: [item])])])
        let failure = await send(.anyDesk)
        XCTAssertNil(failure)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(button.kids.count, 0, "меню сеанса не открывалось")
    }

    func testMissingOrDisabledItemClosesMenu() async {
        for program in RemoteProgram.allCases {
            show(program, item: nil)
            var failure = await send(program)
            XCTAssertEqual(failure, .noCtrlAltDel(program))
            XCTAssertEqual(closed, 1, "открытое меню закрыто")
            show(program, item: program == .anyDesk ? "Ctrl + Alt + Del" : "Send Ctrl + Alt + Del", enabled: false)
            failure = await send(program)
            XCTAssertEqual(failure, .noCtrlAltDel(program))
            XCTAssertEqual(sent, 0)
        }
    }

    func testOnlyIntoOwnSession() async {
        show(.teamViewer, item: "Send Ctrl + Alt + Del", title: "987 654 321")
        var failure = await send(.teamViewer, confirmed: true)
        XCTAssertEqual(failure, .otherSession)
        show(.teamViewer, item: "Send Ctrl + Alt + Del", title: "KASSA-2")
        failure = await send(.teamViewer)
        XCTAssertEqual(failure, .needsConfirmation)
        XCTAssertEqual(sent, 0)
        failure = await send(.teamViewer, confirmed: true)
        XCTAssertNil(failure)
        XCTAssertEqual(sent, 1)
        show(.teamViewer, item: "Send Ctrl + Alt + Del")
        failure = await send(.teamViewer, stillAsked: { false })
        XCTAssertEqual(failure, .promptGone)
        show(.teamViewer, item: "Send Ctrl + Alt + Del")
        launcher.teams[pid] = "FAKE"
        failure = await send(.teamViewer)
        XCTAssertNotNil(failure)
        XCTAssertEqual(sent, 0)
    }
}
