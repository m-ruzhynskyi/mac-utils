import CoreGraphics
import MUCore
@testable import MUMoonlightKeys
import XCTest

/// 06.12, 1.13.2: «зажимает и печатает буквы» на ПК. Sunshine повторяет клавишу, пока не пришло её отпускание.
/// Здесь — то, что зависит от Mac Utils: замена, нажатая на ПК, отпускается при любом сбросе перехвата; обычный набор
/// (заглавные, Ctrl+буква) идёт настоящими событиями; опоздание событий к перехвату видно в журнале.
@MainActor
final class MoonlightStuckKeysTests: XCTestCase {
    private let cmd = KeyMods.command.flags
    private let shift = KeyMods.shift.flags
    /// ⇧⌘X — снимок Mac Utils (как у пользователя): с ⇧ может начаться горячая клавиша.
    private let screenshot = MoonlightReservedKey(id: 2, keyCode: Int(KeyCode.x), carbonModifiers: 0x0100 | 0x0200)

    /// Что дошло до Moonlight: нажатые клавиши (коды) и модификаторы.
    private final class PC {
        var pressed: Set<String> = []
        var posted: [KeyStroke] = []

        func apply(_ type: CGEventType, _ event: CGEvent) {
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            switch type {
            case .keyDown: pressed.insert("key\(code)")
            case .keyUp: pressed.remove("key\(code)")
            case .flagsChanged:
                if KeyStroke(.flags, code, event.flags.rawValue).modifierDown == true { pressed.insert("mod\(code)") } else { pressed.remove("mod\(code)") }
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

    private func real(_ stroke: KeyStroke) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(stroke.keyCode), keyDown: stroke.kind != .up)!
        if stroke.kind == .flags { event.type = .flagsChanged }
        event.flags = CGEventFlags(rawValue: stroke.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 1)
        return event
    }

    /// Перехват по умолчанию (HID, свои события через HID, Ctrl настоящим нажатием); свои события сразу доходят до ПК.
    private func makeTap(_ pc: PC, reserved: [MoonlightReservedKey] = [], bypass: @escaping () -> Bool = { false }) -> MoonlightKeysTap {
        var machine = MoonlightKeysMachine()
        machine.controlMode = .press
        let tap = MoonlightKeysTap(level: .hid, route: .hid, machine: machine)
        tap.frontPID = { 42 }
        tap.reservedKeys = { reserved }
        tap.bypass = bypass
        tap.post = { strokes, _, _ in
            for stroke in strokes {
                pc.posted.append(stroke)
                let event = MoonlightSystem.event(stroke, source: nil)!
                if tap.handle(type: self.type(stroke), event: event) { pc.apply(self.type(stroke), event) }
            }
        }
        tap.postEvent = { event in
            if tap.handle(type: event.type, event: event) { pc.apply(event.type, event) }
        }
        return tap
    }

    private func press(_ tap: MoonlightKeysTap, _ pc: PC, _ strokes: [KeyStroke]) {
        for stroke in strokes {
            let event = real(stroke)
            if tap.handle(type: type(stroke), event: event) { pc.apply(type(stroke), event) }
        }
    }

    func testReplacementHeldWhenTapIsResetIsReleasedOnPC() {
        // ⌘C → Ctrl+C (Ctrl настоящим нажатием); macOS отключила перехват, пока C держат: раньше `reset()` забывал замену,
        // отпускание C уходило как есть, Ctrl оставался нажатым на ПК.
        let pc = PC()
        let tap = makeTap(pc)
        press(tap, pc, [KeyStroke(.flags, MoonlightKeys.keyLeftCommand, cmd), KeyStroke(.down, KeyCode.c, cmd)])
        XCTAssertEqual(pc.pressed, ["mod59", "key8"], "на ПК Ctrl+C нажаты")
        XCTAssertEqual(tap.releaseKeys(), 2, "отпускание C и Ctrl")
        XCTAssertEqual(pc.pressed, [], "на ПК ничего не нажато")
        press(tap, pc, [KeyStroke(.up, KeyCode.c, cmd), KeyStroke(.flags, MoonlightKeys.keyLeftCommand, 0)])
        XCTAssertFalse(pc.pressed.contains("mod59"), "Ctrl не нажат и после настоящих отпусканий")
        XCTAssertEqual(tap.releaseKeys(), 0, "отпускать больше нечего")
    }

    func testOpeningMacSwitcherReleasesReplacementOnPC() {
        // Переключатель программ Mac открыт (`bypass`): раньше — `machine.reset()` без отпусканий.
        let pc = PC()
        var open = false
        let tap = makeTap(pc, bypass: { open })
        press(tap, pc, [KeyStroke(.flags, MoonlightKeys.keyLeftCommand, cmd), KeyStroke(.down, KeyCode.c, cmd)])
        open = true
        press(tap, pc, [KeyStroke(.down, KeyCode.tab, cmd)])
        XCTAssertFalse(pc.pressed.contains("mod59"), "Ctrl на ПК отпущен")
        XCTAssertFalse(pc.pressed.contains("key8"), "C на ПК отпущена")
    }

    func testCapitalAndControlLettersGoAsRealEvents() {
        // ⇧A, ⇧B и Ctrl+C при горячей клавише ⇧⌘X: ни одного своего события — Mac Utils в набор не вмешивается.
        let pc = PC()
        let tap = makeTap(pc, reserved: [screenshot])
        let ctrl = KeyMods.control.flags
        press(tap, pc, [KeyStroke(.flags, 56, shift), KeyStroke(.down, KeyCode.a, shift), KeyStroke(.up, KeyCode.a, shift),
                        KeyStroke(.down, KeyCode.b, shift), KeyStroke(.flags, 56, 0), KeyStroke(.up, KeyCode.b, 0),
                        KeyStroke(.flags, 59, ctrl), KeyStroke(.down, KeyCode.c, ctrl), KeyStroke(.up, KeyCode.c, ctrl), KeyStroke(.flags, 59, 0)])
        XCTAssertEqual(pc.posted, [], "свои события не нужны")
        XCTAssertEqual(tap.eventsInFlight, 0)
        XCTAssertEqual(pc.pressed, [])
    }

    func testLagFromEventTimestamp() {
        // Apple silicon: метка в тиках mach (41,67 нс); Intel и «наносекунды» — в нс.
        let tick = 125.0 / 3.0
        let machNow: UInt64 = 8_545_722_173_256
        let nanosNow = UInt64(Double(machNow) * tick)
        let halfSecondTicks = UInt64(0.5e9 / tick)
        XCTAssertEqual(MoonlightKeysLag.lag(timestamp: machNow - halfSecondTicks, machNow: machNow, nanosNow: nanosNow, nanosPerTick: tick)!, 0.5, accuracy: 0.001)
        XCTAssertEqual(MoonlightKeysLag.lag(timestamp: nanosNow - 300_000_000, machNow: machNow, nanosNow: nanosNow, nanosPerTick: tick)!, 0.3, accuracy: 0.001)
        XCTAssertEqual(MoonlightKeysLag.lag(timestamp: 1_000_000, machNow: 1_250_000_000, nanosNow: 1_250_000_000, nanosPerTick: 1)!, 1.249, accuracy: 0.001, "Intel")
        XCTAssertNil(MoonlightKeysLag.lag(timestamp: 0, machNow: machNow, nanosNow: nanosNow, nanosPerTick: tick), "своё событие без метки")
        XCTAssertNil(MoonlightKeysLag.lag(timestamp: nanosNow + 5, machNow: machNow, nanosNow: nanosNow, nanosPerTick: tick), "из будущего")
    }

    func testLagIsLoggedOncePerWindowWithoutKeyCodes() {
        var lag = MoonlightKeysLag()
        XCTAssertNil(lag.record(0.01, at: 0), "быстрые события — ничего")
        XCTAssertNil(lag.record(nil, at: 1))
        XCTAssertNil(lag.record(0.6, at: 2), "окно началось")
        XCTAssertNil(lag.record(0.25, at: 10))
        XCTAssertNil(lag.record(0.05, at: 20))
        let line = lag.record(0.01, at: 33)
        XCTAssertEqual(line, "2 нажатий/отпусканий дошли до перехвата с опозданием ≥ 200 мс, наибольшее 600 мс — главный поток Mac Utils был занят")
        XCTAssertNil(lag.record(0.01, at: 70), "после записи — заново")
    }
}
