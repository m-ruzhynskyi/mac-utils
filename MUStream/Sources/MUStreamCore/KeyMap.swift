/// Клавіша на ПК: код Win32 VK за розкладкою US (так її чекає Sunshine) і ознака «розширена» (префікс E0).
public struct PCKey: Hashable, Sendable, CustomStringConvertible {
    public let vk: UInt8
    public let extended: Bool
    public init(_ vk: UInt8, extended: Bool = false) {
        self.vk = vk
        self.extended = extended
    }

    public static let shift = PCKey(0xA0), rightShift = PCKey(0xA1)
    public static let control = PCKey(0xA2), rightControl = PCKey(0xA3, extended: true)
    public static let alt = PCKey(0xA4), rightAlt = PCKey(0xA5, extended: true)
    public static let win = PCKey(0x5B, extended: true)
    public static let l = PCKey(0x4C)
    public static let capsLock = PCKey(0x14), backspace = PCKey(0x08), f4 = PCKey(0x73), space = PCKey(0x20)
    public static let home = PCKey(0x24, extended: true), end = PCKey(0x23, extended: true)
    public static func letter(_ c: Character) -> PCKey { PCKey(c.asciiValue ?? 0) }

    public var description: String { "VK_" + String(vk, radix: 16, uppercase: true) }
}

/// Коди клавіш Mac (`NSEvent.keyCode`) → клавіші ПК. За положенням клавіші, а не за символом: українська й інші
/// розкладки працюють, бо мову обирає ПК.
public enum KeyMap {
    public static let leftCommand: UInt16 = 55, rightCommand: UInt16 = 54
    public static let leftShift: UInt16 = 56, rightShift: UInt16 = 60
    public static let leftOption: UInt16 = 58, rightOption: UInt16 = 61
    public static let leftControl: UInt16 = 59, rightControl: UInt16 = 62
    public static let capsLock: UInt16 = 57

    public static func pcKey(_ code: UInt16) -> PCKey? { table[code] }

    private static let table: [UInt16: PCKey] = {
        var t: [UInt16: PCKey] = [:]
        let letters: [(UInt16, Character)] = [
            (0, "A"), (11, "B"), (8, "C"), (2, "D"), (14, "E"), (3, "F"), (5, "G"), (4, "H"), (34, "I"), (38, "J"), (40, "K"),
            (37, "L"), (46, "M"), (45, "N"), (31, "O"), (35, "P"), (12, "Q"), (15, "R"), (1, "S"), (17, "T"), (32, "U"),
            (9, "V"), (13, "W"), (7, "X"), (16, "Y"), (6, "Z"),
            (29, "0"), (18, "1"), (19, "2"), (20, "3"), (21, "4"), (23, "5"), (22, "6"), (26, "7"), (28, "8"), (25, "9"),
        ]
        for (code, c) in letters { t[code] = .letter(c) }
        let plain: [(UInt16, UInt8)] = [
            (36, 0x0D), (48, 0x09), (49, 0x20), (51, 0x08), (53, 0x1B),
            (27, 0xBD), (24, 0xBB), (33, 0xDB), (30, 0xDD), (42, 0xDC), (41, 0xBA), (39, 0xDE), (43, 0xBC), (47, 0xBE), (44, 0xBF),
            (50, 0xC0),  // `
            (10, 0xE2),  // клавіша біля лівого Shift на ISO-клавіатурі
            // F1–F20
            (122, 0x70), (120, 0x71), (99, 0x72), (118, 0x73), (96, 0x74), (97, 0x75), (98, 0x76), (100, 0x77),
            (101, 0x78), (109, 0x79), (103, 0x7A), (111, 0x7B), (105, 0x7C), (107, 0x7D), (113, 0x7E), (106, 0x7F),
            (64, 0x80), (79, 0x81), (80, 0x82), (90, 0x83),
            // Цифровий блок
            (82, 0x60), (83, 0x61), (84, 0x62), (85, 0x63), (86, 0x64), (87, 0x65), (88, 0x66), (89, 0x67), (91, 0x68), (92, 0x69),
            (67, 0x6A), (69, 0x6B), (78, 0x6D), (65, 0x6E), (71, 0x90), (81, 0xBB),
        ]
        for (code, vk) in plain { t[code] = PCKey(vk) }
        let extended: [(UInt16, UInt8)] = [
            (76, 0x0D), (75, 0x6F), (116, 0x21), (121, 0x22), (119, 0x23), (115, 0x24),
            (123, 0x25), (126, 0x26), (124, 0x27), (125, 0x28), (114, 0x2D), (117, 0x2E), (110, 0x5D),
        ]
        for (code, vk) in extended { t[code] = PCKey(vk, extended: true) }
        return t
    }()
}

/// Модифікатори, натиснуті на Mac.
public struct MacMods: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let command = MacMods(rawValue: 1), shift = MacMods(rawValue: 2)
    public static let control = MacMods(rawValue: 4), option = MacMods(rawValue: 8)
}
