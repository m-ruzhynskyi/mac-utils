import CoreGraphics
import MUCore
@testable import MUMoonlightKeys
import XCTest

/// Залипающий ⇧ на ПК (04.12, Moonlight → Sunshine): свои события перехват шлёт через HID (умолчание: перехват HID,
/// свои события HID) — в конец очереди событий. Настоящие события, что уже стоят в очереди (главный поток был занят),
/// приходили в Moonlight раньше них: отпускание раньше нажатия — ⇧ и буква оставались нажатыми на ПК, Sunshine
/// повторял букву («печатает очень много»). Здесь очередь моделируется: свои события встают в её конец и снова
/// проходят через перехват, как на HID; Moonlight считает нажатые клавиши.
@MainActor
final class MoonlightKeysOrderTests: XCTestCase {
    private let shift = KeyMods.shift.flags
    private let cmd = KeyMods.command.flags
    /// ⌥⇧H — горячая клавиша Mac Utils: с ⇧ может начаться она, поэтому одиночный ⇧ придерживается.
    private let optShiftH = MoonlightReservedKey(id: 37, keyCode: Int(KeyCode.h), carbonModifiers: 0x0800 | 0x0200)

    private func down(_ code: Int64, _ flags: UInt64) -> KeyStroke { KeyStroke(.down, code, flags) }
    private func up(_ code: Int64, _ flags: UInt64) -> KeyStroke { KeyStroke(.up, code, flags) }
    private func flags(_ code: Int64, _ flags: UInt64) -> KeyStroke { KeyStroke(.flags, code, flags) }

    /// Очередь событий окна (HID) и то, что из неё дошло до Moonlight.
    private final class Stream {
        var queue: [(CGEventType, CGEvent)] = []
        var delivered: [String] = []
        var pressed: Set<String> = []
        var lost = false  // свои события не возвращаются (например, отправка не удалась)

        func record(_ type: CGEventType, _ event: CGEvent) {
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            switch type {
            case .keyDown: pressed.insert("key\(code)"); delivered.append("↓\(code)")
            case .keyUp: pressed.remove("key\(code)"); delivered.append("↑\(code)")
            case .flagsChanged:
                let isDown = KeyStroke(.flags, code, event.flags.rawValue).modifierDown == true
                if isDown { pressed.insert("mod\(code)") } else { pressed.remove("mod\(code)") }
                delivered.append(isDown ? "⇣\(code)" : "⇡\(code)")
            case .leftMouseDown: pressed.insert("mouse"); delivered.append("🖱↓")
            case .leftMouseUp: pressed.remove("mouse"); delivered.append("🖱↑")
            default: break
            }
        }
    }

    private func type(_ stroke: KeyStroke) -> CGEventType {
        switch stroke.kind {
        case .down: return .keyDown
        case .up: return .keyUp
        case .flags: return .flagsChanged
        }
    }

    /// Событие как с клавиатуры (отправитель — не этот процесс).
    private func real(_ stroke: KeyStroke) -> (CGEventType, CGEvent) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(stroke.keyCode), keyDown: stroke.kind != .up)!
        if stroke.kind == .flags { event.type = .flagsChanged }
        event.flags = CGEventFlags(rawValue: stroke.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 1)
        return (type(stroke), event)
    }

    private func click(_ type: CGEventType) -> (CGEventType, CGEvent) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 5, y: 5), mouseButton: .left)!
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 1)
        return (type, event)
    }

    /// Перехват по умолчанию (HID, свои события через HID): отправленное встаёт в конец той же очереди.
    private func tap(_ stream: Stream, reserved: [MoonlightReservedKey]) -> MoonlightKeysTap {
        var machine = MoonlightKeysMachine()
        machine.controlMode = .press  // как по умолчанию (`MoonlightProbeOptions`)
        let tap = MoonlightKeysTap(level: .hid, route: .hid, machine: machine)
        tap.frontPID = { 42 }
        tap.reservedKeys = { reserved }
        tap.post = { strokes, _, _ in
            guard !stream.lost else { return }
            for stroke in strokes {
                let event = MoonlightSystem.event(stroke, source: nil)!
                stream.queue.append((self.type(stroke), event))
            }
        }
        tap.postEvent = { event in
            guard !stream.lost else { return }
            stream.queue.append((event.type, event))
        }
        return tap
    }

    /// Главный поток освободился: перехват разбирает очередь по одному событию, пропущенные доходят до Moonlight.
    private func drain(_ stream: Stream, _ tap: MoonlightKeysTap) {
        var guardCount = 0
        while !stream.queue.isEmpty, guardCount < 200 {
            guardCount += 1
            let (type, event) = stream.queue.removeFirst()
            if tap.handle(type: type, event: event) { stream.record(type, event) }
        }
    }

    func testFastShiftLetterQueuedWhileBusyLeavesNothingPressed() {
        // ⇧, A, отпустить A, отпустить ⇧ — всё пришло, пока главный поток Mac Utils был занят.
        let stream = Stream()
        let tap = tap(stream, reserved: [optShiftH])
        stream.queue = [real(flags(56, shift)), real(down(KeyCode.a, shift)), real(up(KeyCode.a, shift)), real(flags(56, 0))]
        drain(stream, tap)
        XCTAssertEqual(stream.delivered, ["⇣56", "↓0", "↑0", "⇡56"], "⇧ и A — нажатие раньше отпускания")
        XCTAssertEqual(stream.pressed, [], "на ПК ничего не осталось нажатым (Sunshine не повторяет A)")
    }

    private let keyE: Int64 = 14

    func testCommandOtherKeyQueuedWhileBusyLeavesNothingPressed() {
        // ⌘E вне таблицы: ⌘ придержана, потом Win и E уходят своими событиями.
        let stream = Stream()
        let tap = tap(stream, reserved: [])
        stream.queue = [real(flags(55, cmd)), real(down(keyE, cmd)), real(up(keyE, cmd)), real(flags(55, 0))]
        drain(stream, tap)
        XCTAssertEqual(stream.delivered, ["⇣55", "↓14", "↑14", "⇡55"])
        XCTAssertEqual(stream.pressed, [])
    }

    func testCommandCQueuedWhileBusyLeavesNoControlPressed() {
        // ⌘C → Ctrl+C настоящим нажатием Ctrl (умолчание): Ctrl и C своими событиями, отпускания — тоже.
        let stream = Stream()
        let tap = tap(stream, reserved: [])
        stream.queue = [real(flags(55, cmd)), real(down(KeyCode.c, cmd)), real(up(KeyCode.c, cmd)), real(flags(55, 0))]
        drain(stream, tap)
        XCTAssertEqual(stream.delivered, ["⇣59", "↓8", "↑8", "⇡59"])
        XCTAssertEqual(stream.pressed, [])
    }

    func testShiftClickQueuedWhileBusyKeepsMouseAndShiftOrder() {
        let stream = Stream()
        let tap = tap(stream, reserved: [optShiftH])
        stream.queue = [real(flags(56, shift)), click(.leftMouseDown), click(.leftMouseUp), real(flags(56, 0))]
        drain(stream, tap)
        XCTAssertEqual(stream.delivered, ["⇣56", "🖱↓", "🖱↑", "⇡56"], "⇧-щелчок: ⇧, щелчок, отпускания — по порядку")
        XCTAssertEqual(stream.pressed, [], "ни ⇧, ни кнопка мыши не залипли")
    }

    func testHoldTimerFiringBeforeQueuedReleaseLeavesNothingPressed() {
        // ⌥ придержан; отпускание ⌥ уже в очереди, а таймер придержки (0,3 с) сработал раньше, чем перехват его разобрал.
        let stream = Stream()
        let tap = tap(stream, reserved: [optShiftH])
        let opt = KeyMods.option.flags
        stream.queue = [real(flags(58, opt))]
        drain(stream, tap)
        XCTAssertEqual(stream.delivered, [], "⌥ придержан")
        stream.queue = [real(flags(58, 0))]
        tap.releaseHeldModifiersNow()
        drain(stream, tap)
        XCTAssertEqual(stream.delivered, ["⇣58", "⇡58"])
        XCTAssertEqual(stream.pressed, [])
    }

    func testOrderedRunWithoutQueueIsUnchanged() {
        // Главный поток свободен: каждое событие разбирается сразу — те же события, как до правки.
        let stream = Stream()
        let tap = tap(stream, reserved: [optShiftH])
        for stroke in [flags(56, shift), down(KeyCode.a, shift), up(KeyCode.a, shift), flags(56, 0)] {
            stream.queue.append(real(stroke))
            drain(stream, tap)
        }
        XCTAssertEqual(stream.delivered, ["⇣56", "↓0", "↑0", "⇡56"])
        XCTAssertEqual(tap.eventsInFlight, 0)
    }

    func testLostOwnEventsStopHoldingRealOnesAfterLimit() {
        // Свои события не вернулись (отправка не удалась): настоящие идут своими копиями, а через
        // `inFlightLimit` — снова как есть.
        let stream = Stream()
        var now: TimeInterval = 100
        let tap = tap(stream, reserved: [])
        tap.now = { now }
        stream.lost = true
        stream.queue = [real(flags(55, cmd)), real(down(keyE, cmd))]
        drain(stream, tap)
        XCTAssertEqual(tap.eventsInFlight, 2, "Win и E отправлены и не вернулись")
        now += MoonlightKeysTap.inFlightLimit + 0.1
        stream.lost = false
        stream.queue = [real(up(keyE, cmd))]
        drain(stream, tap)
        XCTAssertEqual(tap.eventsInFlight, 0)
        XCTAssertEqual(stream.delivered, ["↑14"], "пропущено как есть, без копии")
    }
}

@MainActor
final class MoonlightKeysOrderFuseTests: XCTestCase {
    func testCopyThatComesBackUnmarkedDoesNotLoop() {
        // Худший случай: своя копия вернулась без пометки и с чужим отправителем — без предохранителя она снова ушла бы
        // копией, и так по кругу. Предохранитель копий перестаёт ждать — события идут как есть, перехват жив.
        let tap = MoonlightKeysTap(level: .hid, route: .hid)
        tap.frontPID = { 42 }
        var queue: [CGEvent] = []
        tap.post = { strokes, _, _ in queue += strokes.map { MoonlightSystem.event($0, source: nil)! } }
        tap.postEvent = { event in
            event.setIntegerValueField(.eventSourceUserData, value: 0)
            event.setIntegerValueField(.eventSourceUnixProcessID, value: 1)
            queue.append(event)
        }
        let cmd = KeyMods.command.flags
        let make = { (stroke: KeyStroke) -> CGEvent in
            let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(stroke.keyCode), keyDown: stroke.kind != .up)!
            if stroke.kind == .flags { e.type = .flagsChanged }
            e.flags = CGEventFlags(rawValue: stroke.flags)
            e.setIntegerValueField(.eventSourceUnixProcessID, value: 1)
            return e
        }
        XCTAssertFalse(tap.handle(type: .flagsChanged, event: make(KeyStroke(.flags, 55, cmd))))
        XCTAssertFalse(tap.handle(type: .keyDown, event: make(KeyStroke(.down, 14, cmd))), "Win и E — своими событиями, в пути")
        queue.insert(make(KeyStroke(.up, 14, cmd)), at: 0)  // отпускание E стояло в очереди раньше них
        var passed = 0, steps = 0
        while !queue.isEmpty, steps < 1000 {
            steps += 1
            let e = queue.removeFirst()
            if tap.handle(type: e.type, event: e) { passed += 1 }
        }
        XCTAssertLessThan(steps, 1000, "петли нет")
        XCTAssertEqual(tap.eventsInFlight, 0)
        XCTAssertGreaterThanOrEqual(passed, 3)
    }
}

/// Ревью #259, п. 1: свои события теряются всё время — ввод не глотается дольше `inFlightLimit`.
@MainActor
final class MoonlightKeysLostOwnTests: XCTestCase {
    private let cmd = KeyMods.command.flags

    private func real(_ type: CGEventType, _ code: Int64 = 0, _ flags: UInt64 = 0) -> CGEvent {
        let event: CGEvent
        switch type {
        case .leftMouseDown, .leftMouseUp:
            event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 5, y: 5), mouseButton: .left)!
        default:
            event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: type != .keyUp)!
            if type == .flagsChanged { event.type = .flagsChanged }
            event.flags = CGEventFlags(rawValue: flags)
        }
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 1)
        return event
    }

    /// Перехват, у которого свои события (замены и копии) не возвращаются никогда.
    private func lossyTap(clock: @escaping @MainActor () -> TimeInterval) -> (MoonlightKeysTap, () -> Int) {
        var sent = 0
        let tap = MoonlightKeysTap(level: .hid, route: .hid)
        tap.frontPID = { 42 }
        tap.now = clock
        tap.post = { strokes, _, _ in sent += strokes.count }
        tap.postEvent = { _ in sent += 1 }
        return (tap, { sent })
    }

    func testConstantLossSwallowsInputAtMostOneSecond() {
        var now: TimeInterval = 100
        let (tap, _) = lossyTap { now }
        XCTAssertFalse(tap.handle(type: .flagsChanged, event: real(.flagsChanged, 55, cmd)), "⌘ придержана")
        XCTAssertFalse(tap.handle(type: .keyDown, event: real(.keyDown, 14, cmd)), "⌘E → Win и E своими событиями (потеряются)")
        _ = tap.handle(type: .flagsChanged, event: real(.flagsChanged, 55, 0))
        // 20 событий раз в 0,5 с: буква и щелчок по очереди. Проба ревью: до правки не доходило ни одно.
        var passedAt: [TimeInterval] = []
        for i in 0..<20 {
            now += 0.5
            let types: [CGEventType] = [.keyDown, .keyUp, .leftMouseDown, .leftMouseUp]
            let type = types[i % types.count]
            if tap.handle(type: type, event: real(type, 0)) { passedAt.append(now - 100) }
        }
        let swallowed = 20 - passedAt.count
        XCTAssertLessThanOrEqual(swallowed, 2, "глотается не дольше ~1 с (два события по 0,5 с)")
        XCTAssertEqual(passedAt.first.map { $0 <= 1.5 }, true, "к 1,5 с ввод снова идёт")
        XCTAssertTrue(tap.ownEventsLost)
        // Дальше потеря продолжается — новые замены ввод не глотают.
        XCTAssertFalse(tap.handle(type: .flagsChanged, event: real(.flagsChanged, 55, cmd)))
        XCTAssertFalse(tap.handle(type: .keyDown, event: real(.keyDown, 14, cmd)))
        now += 0.1
        XCTAssertTrue(tap.handle(type: .keyUp, event: real(.keyUp, 14, cmd)), "свои не возвращаются — событие как есть, без ожидания")
    }

    func testOwnEventReturningRestoresOrdering() {
        var now: TimeInterval = 100
        var queue: [CGEvent] = []
        var lost = true
        let tap = MoonlightKeysTap(level: .hid, route: .hid)
        tap.frontPID = { 42 }
        tap.now = { now }
        tap.post = { strokes, _, _ in if !lost { queue += strokes.map { MoonlightSystem.event($0, source: nil)! } } }
        tap.postEvent = { if !lost { queue.append($0) } }
        _ = tap.handle(type: .flagsChanged, event: real(.flagsChanged, 55, cmd))
        _ = tap.handle(type: .keyDown, event: real(.keyDown, 14, cmd))
        now += 1.1
        XCTAssertTrue(tap.handle(type: .keyUp, event: real(.keyUp, 14, cmd)))
        XCTAssertTrue(tap.ownEventsLost)
        // Путь починился: своё помеченное событие вернулось — порядок снова держим.
        lost = false
        _ = tap.handle(type: .flagsChanged, event: real(.flagsChanged, 55, 0))
        _ = tap.handle(type: .flagsChanged, event: real(.flagsChanged, 55, cmd))
        _ = tap.handle(type: .keyDown, event: real(.keyDown, 14, cmd))
        XCTAssertEqual(queue.count, 2, "Win и E в пути")
        XCTAssertTrue(tap.handle(type: .flagsChanged, event: queue.removeFirst()), "своё вернулось")
        XCTAssertFalse(tap.ownEventsLost)
        XCTAssertFalse(tap.handle(type: .keyUp, event: real(.keyUp, 14, cmd)), "E ещё в пути — отпускание уходит копией следом")
    }

    func testOtherMacUtilsEventsDoNotCountAsReturned() {
        // HiddenScreen (EventPoster) шлёт свои события через HID: свои по pid, без пометки — счёт не трогают.
        var now: TimeInterval = 100
        let (tap, _) = lossyTap { now }
        _ = tap.handle(type: .flagsChanged, event: real(.flagsChanged, 55, cmd))
        _ = tap.handle(type: .keyDown, event: real(.keyDown, 14, cmd))
        XCTAssertEqual(tap.eventsInFlight, 2)
        let hidden = real(.keyDown, 3)
        hidden.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
        XCTAssertTrue(tap.handle(type: .keyDown, event: hidden), "своё по pid — как есть")
        XCTAssertEqual(tap.eventsInFlight, 2, "счёт своих в пути не уменьшился")
    }
}
