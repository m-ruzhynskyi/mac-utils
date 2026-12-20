import CoreGraphics
import MUCore
@testable import MUMoonlightKeys
import XCTest

/// Перехват Windows App (20.12, «клавиши залипают по RDP»): что нажато заменой — всегда отпускается, обработчик не ждёт
/// ни Windows App, ни главный поток. События только создаются, в систему ничего не уходит.
final class WindowsAppKeysTapTests: XCTestCase {
    /// Окно сеанса впереди и что отправлено в Windows App.
    private final class World: @unchecked Sendable {
        let lock = NSLock()
        private var _front: pid_t? = 77
        private var _sent: [(KeyStroke, pid_t)] = []
        private var _bypass = false
        var front: pid_t? { get { lock.withLock { _front } } set { lock.withLock { _front = newValue } } }
        var bypass: Bool { get { lock.withLock { _bypass } } set { lock.withLock { _bypass = newValue } } }
        var sent: [(KeyStroke, pid_t)] { lock.withLock { _sent } }
        func post(_ strokes: [KeyStroke], _ pid: pid_t) { lock.withLock { _sent += strokes.map { ($0, pid) } } }
    }

    private let cmd = KeyMods.command.flags
    private let ctrl = KeyMods.control.flags

    private func makeTap(_ world: World) -> WindowsAppKeysTap {
        WindowsAppKeysTap(front: { world.front }, bypass: { world.bypass }, post: { world.post($0, $1) })
    }

    private func event(_ code: Int64, down: Bool, flags: UInt64, isRepeat: Bool = false) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down))
        event.flags = CGEventFlags(rawValue: flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        if isRepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        return event
    }

    func testPairGoesToPCWithSameReplacement() throws {
        let world = World(), tap = makeTap(world)
        let down = try event(KeyCode.s, down: true, flags: cmd), up = try event(KeyCode.s, down: false, flags: cmd)
        XCTAssertTrue(tap.handle(type: .keyDown, event: down))
        XCTAssertTrue(tap.handle(type: .keyUp, event: up))
        for event in [down, up] {
            XCTAssertTrue(event.flags.contains(.maskControl))
            XCTAssertFalse(event.flags.contains(.maskCommand))
        }
        tap.frontChanged()
        XCTAssertTrue(world.sent.isEmpty, "всё уже отпущено — лишнего отпускания нет")
    }

    /// Нажали ⌘S, окно сеанса ушло (⌘Tab, щелчок): Ctrl+S отпускается на ПК сразу, прямо в процесс Windows App, а
    /// настоящие автоповтор и отпускание новой программе не достаются.
    func testFocusLossReleasesOnPC() throws {
        let world = World(), tap = makeTap(world)
        XCTAssertTrue(tap.handle(type: .keyDown, event: try event(KeyCode.s, down: true, flags: cmd)))
        world.front = nil
        tap.frontChanged()
        XCTAssertEqual(world.sent.map(\.0), [KeyStroke(.up, KeyCode.s, ctrl)])
        XCTAssertEqual(world.sent.map(\.1), [77])
        XCTAssertFalse(tap.handle(type: .keyDown, event: try event(KeyCode.s, down: true, flags: cmd, isRepeat: true)), "автоповтор ⌘S")
        XCTAssertFalse(tap.handle(type: .keyUp, event: try event(KeyCode.s, down: false, flags: cmd)))
        XCTAssertEqual(world.sent.count, 1, "отпущено один раз")
        // Следующее нажатие в программе Mac — обычное.
        let next = try event(KeyCode.s, down: true, flags: cmd)
        XCTAssertTrue(tap.handle(type: .keyDown, event: next))
        XCTAssertTrue(next.flags.contains(.maskCommand))
    }

    /// Уведомление о смене программы опоздало (главный поток занят) — отпускание уйдёт на первом же событии клавиатуры.
    func testFocusLossNoticedOnNextEvent() throws {
        let world = World(), tap = makeTap(world)
        _ = tap.handle(type: .keyDown, event: try event(KeyCode.left, down: true, flags: cmd))
        world.front = nil
        XCTAssertTrue(tap.handle(type: .flagsChanged, event: try event(MoonlightKeys.keyLeftCommand, down: false, flags: 0)))
        XCTAssertEqual(world.sent.map(\.0.kind), [.up])
        XCTAssertEqual(world.sent.map(\.0.keyCode), [KeyCode.home])
    }

    /// Удержанный ⌘Q закрыл программу на ПК, и впереди оказалось другое окно: автоповтор не закроет программу Mac.
    func testHeldCommandQDoesNotReachNextApp() throws {
        let world = World(), tap = makeTap(world)
        XCTAssertFalse(tap.handle(type: .keyDown, event: try event(KeyCode.q, down: true, flags: cmd)))
        XCTAssertEqual(world.sent.map(\.0), WindowsAppKeys.altF4KeyOnly)
        world.front = nil
        tap.frontChanged()
        XCTAssertFalse(tap.handle(type: .keyDown, event: try event(KeyCode.q, down: true, flags: cmd, isRepeat: true)))
        XCTAssertFalse(tap.handle(type: .keyUp, event: try event(KeyCode.q, down: false, flags: cmd)))
        XCTAssertEqual(world.sent.count, 2, "только F4 нажата и отпущена")
    }

    /// macOS отключала перехват или его сняли: нажатое заменой отпускается, даже если Windows App уже не впереди.
    func testDisabledOrStoppedTapReleases() throws {
        for stop in [false, true] {
            let world = World(), tap = makeTap(world)
            _ = tap.handle(type: .keyDown, event: try event(KeyCode.s, down: true, flags: cmd))
            world.front = nil
            if stop { tap.stop() } else { tap.tapWasDisabled() }
            XCTAssertEqual(world.sent.map(\.0), [KeyStroke(.up, KeyCode.s, ctrl)], "снят: \(stop)")
            XCTAssertEqual(world.sent.map(\.1), [77])
        }
    }

    func testOverlayGetsKeyAsIs() throws {
        let world = World(), tap = makeTap(world)
        world.bypass = true
        let down = try event(KeyCode.s, down: true, flags: cmd), up = try event(KeyCode.s, down: false, flags: cmd)
        XCTAssertTrue(tap.handle(type: .keyDown, event: down))
        XCTAssertTrue(tap.handle(type: .keyUp, event: up))
        XCTAssertTrue(down.flags.contains(.maskCommand))
        XCTAssertTrue(up.flags.contains(.maskCommand))
        XCTAssertTrue(world.sent.isEmpty)
    }

    /// Оверлей снимка открыли, пока ⌘S нажата: Ctrl+S отпускается на ПК, оверлею достаётся тишина, а не чужое отпускание.
    func testOverlayOpenedWhileKeyHeldReleasesOnPC() throws {
        for isRepeat in [false, true] {
            let world = World(), tap = makeTap(world)
            _ = tap.handle(type: .keyDown, event: try event(KeyCode.s, down: true, flags: cmd))
            world.bypass = true
            if isRepeat { XCTAssertFalse(tap.handle(type: .keyDown, event: try event(KeyCode.s, down: true, flags: cmd, isRepeat: true))) }
            XCTAssertFalse(tap.handle(type: .keyUp, event: try event(KeyCode.s, down: false, flags: cmd)))
            XCTAssertEqual(world.sent.map(\.0), [KeyStroke(.up, KeyCode.s, ctrl)])
        }
    }

    /// Главный поток не ответил, открыт ли оверлей: отпускание уходит на ПК напрямую.
    func testReleaseGoesToPCWhenMainIsBusy() throws {
        let world = World()
        let tap = WindowsAppKeysTap(front: { 77 }, bypass: { nil }, post: { world.post($0, $1) })
        XCTAssertTrue(tap.handle(type: .keyDown, event: try event(KeyCode.left, down: true, flags: cmd)))
        XCTAssertFalse(tap.handle(type: .keyUp, event: try event(KeyCode.left, down: false, flags: cmd)))
        XCTAssertEqual(world.sent.map(\.0), [KeyStroke(.up, KeyCode.home, 0)])
    }

    /// ⌘ отпустили раньше ←: автоповтор не нажимает на ПК голую ←, отпускание — Home.
    func testRepeatAfterModifierReleasedIsSwallowed() throws {
        let world = World(), tap = makeTap(world)
        _ = tap.handle(type: .keyDown, event: try event(KeyCode.left, down: true, flags: cmd))
        XCTAssertFalse(tap.handle(type: .keyDown, event: try event(KeyCode.left, down: true, flags: 0, isRepeat: true)))
        let up = try event(KeyCode.left, down: false, flags: 0)
        XCTAssertTrue(tap.handle(type: .keyUp, event: up))
        XCTAssertEqual(up.getIntegerValueField(.keyboardEventKeycode), KeyCode.home)
    }

    /// Нажатие ушло как есть (окно сеанса ещё не узнали) — автоповтор не превращается в Home: отпустилась бы только она.
    func testRepeatOfRawPressIsNotReplaced() throws {
        let world = World(), tap = makeTap(world)
        world.front = nil
        XCTAssertTrue(tap.handle(type: .keyDown, event: try event(KeyCode.left, down: true, flags: cmd)))
        world.front = 77
        XCTAssertFalse(tap.handle(type: .keyDown, event: try event(KeyCode.left, down: true, flags: cmd, isRepeat: true)))
        let up = try event(KeyCode.left, down: false, flags: cmd)
        XCTAssertTrue(tap.handle(type: .keyUp, event: up))
        XCTAssertEqual(up.getIntegerValueField(.keyboardEventKeycode), KeyCode.left)
    }

    /// Предохранитель петли снимает перехват, но нажатое заменой сначала отпускает.
    func testLoopFuseReleasesHeldKeys() throws {
        let world = World(), tap = makeTap(world)
        _ = tap.handle(type: .keyDown, event: try event(KeyCode.left, down: true, flags: cmd))
        for _ in 0...LoopFuse.limit {
            _ = tap.handle(type: .keyDown, event: try event(KeyCode.q, down: true, flags: cmd))
            _ = tap.handle(type: .keyUp, event: try event(KeyCode.q, down: false, flags: cmd))
        }
        XCTAssertEqual(world.sent.last?.0, KeyStroke(.up, KeyCode.home, 0))
        let sent = world.sent.count
        XCTAssertTrue(tap.handle(type: .keyDown, event: try event(KeyCode.q, down: true, flags: cmd)))
        XCTAssertEqual(world.sent.count, sent, "после срабатывания ничего не шлём")
    }

    /// Нажатие из таблицы решается по свежему ответу об окне: ⌘Q сразу после перехода в сеанс — Alt+F4, а не выход.
    func testReplacementUsesFreshAnswer() throws {
        let world = World()
        let tap = WindowsAppKeysTap(front: { nil }, freshFront: { 77 }, post: { world.post($0, $1) })
        XCTAssertFalse(tap.handle(type: .keyDown, event: try event(KeyCode.q, down: true, flags: cmd)))
        XCTAssertEqual(world.sent.map(\.0), WindowsAppKeys.altF4KeyOnly)
    }

    /// Случайный поток нажатий, смен окна и отключений: каждое нажатие, дошедшее до ПК заменой, отпущено.
    func testRandomStreamLeavesNothingPressed() throws {
        var random = SplitMix(seed: 20_12)
        let codes = [KeyCode.s, KeyCode.left, KeyCode.q, KeyCode.w, KeyCode.c]
        for _ in 0..<200 {
            let world = World(), tap = makeTap(world)
            var pressedOnPC: Set<Int64> = [], physical: Set<Int64> = [], seen = 0
            func drain() {
                for (stroke, _) in world.sent[seen...] {
                    if stroke.kind == .down { pressedOnPC.insert(stroke.keyCode) } else if stroke.kind == .up { pressedOnPC.remove(stroke.keyCode) }
                }
                seen = world.sent.count
            }
            func key(_ code: Int64, down: Bool) throws {
                let isRepeat = down && physical.contains(code)
                let event = try event(code, down: down, flags: cmd, isRepeat: isRepeat)
                if down { physical.insert(code) } else { physical.remove(code) }
                let front = world.front != nil
                let passed = tap.handle(type: down ? .keyDown : .keyUp, event: event)
                drain()
                let out = event.getIntegerValueField(.keyboardEventKeycode)
                // До ПК доходит только то, что пропущено при окне сеанса впереди.
                if passed, front { if down { pressedOnPC.insert(out) } else { pressedOnPC.remove(out) } }
            }
            for _ in 0..<40 {
                switch random.next() % 10 {
                case 0:
                    world.front = world.front == nil ? 77 : nil
                    tap.frontChanged()
                    // Нажатое как есть (⌘C) при потере фокуса отпускает сам Windows App.
                    if world.front == nil { pressedOnPC.remove(KeyCode.c) }
                case 1: tap.tapWasDisabled()
                default:
                    let code = codes[Int(random.next() % UInt64(codes.count))]
                    try key(code, down: !physical.contains(code) || random.next() % 3 == 0)
                }
                drain()
            }
            for code in physical { try key(code, down: false) }
            tap.stop()
            drain()
            XCTAssertTrue(pressedOnPC.isEmpty, "залипли: \(pressedOnPC)")
        }
    }

    private struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    // MARK: Окно сеанса

    private final class Titles: @unchecked Sendable {
        let lock = NSLock()
        private var _answer = WindowsAppSession.Reading.title("Мини-ПК"), _work: [@Sendable () -> Void] = [], _time: TimeInterval = 100, _changes = 0
        var answer: WindowsAppSession.Reading { get { lock.withLock { _answer } } set { lock.withLock { _answer = newValue } } }
        var time: TimeInterval { get { lock.withLock { _time } } set { lock.withLock { _time = newValue } } }
        var changes: Int { lock.withLock { _changes } }
        var pending: Int { lock.withLock { _work.count } }
        func changed() { lock.withLock { _changes += 1 } }
        func add(_ work: @escaping @Sendable () -> Void) { lock.withLock { _work.append(work) } }
        func run() {
            let work = lock.withLock { () -> [@Sendable () -> Void] in defer { _work = [] }; return _work }
            work.forEach { $0() }
        }
    }

    private func makeSession(_ titles: Titles) -> WindowsAppSession {
        WindowsAppSession(read: { _ in titles.answer }, schedule: { titles.add($0) }, now: { titles.time }, onChange: { titles.changed() })
    }

    func testSessionReadsTitleInBackground() {
        let titles = Titles(), session = makeSession(titles)
        XCTAssertNil(session.pid)
        XCTAssertEqual(titles.pending, 0, "Windows App не впереди — не спрашиваем")
        session.setFront(77)
        XCTAssertNil(session.pid, "ответа ещё нет — без замен, но и без ожидания")
        XCTAssertEqual(titles.pending, 1, "один запрос, а не на каждую клавишу")
        titles.run()
        XCTAssertEqual(session.pid, 77)
        XCTAssertEqual(titles.changes, 1)
        XCTAssertEqual(titles.pending, 0, "ответ свежий")
    }

    /// Windows App занят и не отвечает — остаётся прошлый ответ: замены не мигают, и ⌘Q не закроет сеанс.
    func testBusyWindowsAppKeepsLastAnswer() {
        let titles = Titles(), session = makeSession(titles)
        session.setFront(77)
        titles.run()
        titles.answer = .noAnswer
        titles.time += 1
        XCTAssertEqual(session.pid, 77)
        titles.run()
        XCTAssertEqual(session.pid, 77)
        titles.answer = .title("Windows App")
        titles.time += 1
        _ = session.pid
        titles.run()
        XCTAssertNil(session.pid, "Connection Center")
        XCTAssertEqual(titles.changes, 2)
    }

    func testFreshAnswerWaitsButNotForever() {
        let titles = Titles()
        let quick = WindowsAppSession(read: { _ in titles.answer }, now: { titles.time })
        quick.setFront(77)
        XCTAssertEqual(quick.freshPID, 77)
        let silent = makeSession(titles)
        silent.setFront(77)
        let started = ProcessInfo.processInfo.systemUptime
        XCTAssertNil(silent.freshPID, "ответа нет — последний известный")
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 2)
    }

    /// Connection Center → сеанс меньше чем за 0,5 с (⌘`, Q): решает новый заголовок, а не запомненный.
    func testFreshAnswerIgnoresCache() {
        let titles = Titles()
        titles.answer = .title("Windows App")
        let session = WindowsAppSession(read: { _ in titles.answer }, now: { titles.time })
        session.setFront(77)
        XCTAssertNil(session.freshPID)
        titles.answer = .title("Мини-ПК")
        XCTAssertEqual(session.freshPID, 77)
    }

    func testLeavingWindowsAppIsImmediate() {
        let titles = Titles(), session = makeSession(titles)
        session.setFront(77)
        titles.run()
        session.setFront(nil)
        XCTAssertNil(session.pid)
        XCTAssertEqual(titles.changes, 2)
    }

    /// Главный поток занят — ответа не ждём дольше предела.
    @MainActor
    func testAskMainDoesNotWaitForBusyMain() async {
        let started = ProcessInfo.processInfo.systemUptime
        let done = DispatchSemaphore(value: 0)
        final class Out: @unchecked Sendable { var answer: Bool? = true; var took = 0.0 }
        let out = Out()
        DispatchQueue.global().async {
            let t = ProcessInfo.processInfo.systemUptime
            out.answer = WindowsAppKeysTap.askMain(limit: 0.05) { true }
            out.took = ProcessInfo.processInfo.systemUptime - t
            done.signal()
        }
        Self.block(done)
        XCTAssertNil(out.answer)
        XCTAssertLessThan(out.took, 1)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 5)
    }

    /// Главный поток стоит, пока фоновый не закончит.
    private nonisolated static func block(_ done: DispatchSemaphore) { _ = done.wait(timeout: .now() + 5) }
}
