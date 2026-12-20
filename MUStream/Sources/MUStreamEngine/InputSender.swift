import CMoonlight
import Foundation
import MUStreamCore

/// Куди вікно шле клавіші й мишу; у тестах — підставне.
public protocol InputSink {
    mutating func send(_ key: PCKey, down: Bool)
    func move(_ p: PointerMapper.Position)
    /// Зсув захопленої миші.
    func move(dx: Int16, dy: Int16)
    func button(_ button: InputSender.Button, down: Bool)
    func scroll(x: Int16, y: Int16)
}

/// Клавіші й миша → ПК. Викликати з головного потоку.
public struct InputSender: InputSink {
    public enum Button: Int32, Sendable { case left = 1, middle, right, back, forward }

    /// Натиснуті модифікатори: лівий і правий мають спільний біт, тож біт лишається, поки тримають хоч один.
    private var held: Set<PCKey> = []

    public init() {}

    static func bit(_ key: PCKey) -> UInt8 {
        switch key {
        case .shift, .rightShift: 0x01
        case .control, .rightControl: 0x02
        case .alt, .rightAlt: 0x04
        case .win: 0x08
        default: 0
        }
    }

    /// Аргументи `LiSendKeyboardEvent2`; окремо від надсилання — для тестів.
    mutating func event(_ key: PCKey, down: Bool) -> (code: Int16, action: Int8, modifiers: Int8) {
        if Self.bit(key) != 0 { if down { held.insert(key) } else { held.remove(key) } }
        let modifiers = held.reduce(UInt8(0)) { $0 | Self.bit($1) }
        return (Int16(bitPattern: 0x8000 | UInt16(key.vk)), down ? 0x03 : 0x04, Int8(bitPattern: modifiers | (key.extended ? 0x10 : 0)))
    }

    public mutating func send(_ key: PCKey, down: Bool) {
        let e = event(key, down: down)
        LiSendKeyboardEvent2(e.code, e.action, e.modifiers, 0)
    }

    public func move(_ p: PointerMapper.Position) { LiSendMousePositionEvent(p.x, p.y, p.width, p.height) }
    public func move(dx: Int16, dy: Int16) { LiSendMouseMoveEvent(dx, dy) }
    public func button(_ button: Button, down: Bool) { LiSendMouseButtonEvent(down ? 0x07 : 0x08, button.rawValue) }
    public func scroll(x: Int16, y: Int16) {
        if y != 0 { LiSendHighResScrollEvent(y) }
        if x != 0 { LiSendHighResHScrollEvent(x) }
    }
}
