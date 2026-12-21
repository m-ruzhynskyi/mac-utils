import Foundation

/// Перемикання мови. На Mac його робить система за сполученням із «Параметрів → Клавіатура → Сполучення клавіш →
/// Джерела введення» (типово ⌃Space і ⌃⌥Space); саме вікно таке натискання не отримує, і до Windows воно не доходить.
/// Поки фокус у вікні сеансу, MU Stream вимикає ці сполучення macOS і сама шле на ПК Win+Space — перемикання мови Windows.
/// Без системи: розбір збережених сполучень і впізнавання натискання.
public struct InputSourceKeys: Equatable, Sendable {
    /// Номери в `com.apple.symbolichotkeys`: 60 — попереднє джерело введення, 61 — наступне.
    public static let hotKeyIDs = [60, 61]

    public struct Shortcut: Equatable, Hashable, Sendable {
        public let id: Int
        public let keyCode: UInt16
        public let mods: MacMods
        public init(id: Int, keyCode: UInt16, mods: MacMods) { (self.id, self.keyCode, self.mods) = (id, keyCode, mods) }
    }

    /// Увімкнені сполучення перемикання мови.
    public let shortcuts: [Shortcut]

    public init(shortcuts: [Shortcut]) { self.shortcuts = shortcuts }

    /// Типові сполучення macOS, коли користувач їх не змінював (ключів у налаштуваннях немає).
    public static let standard = InputSourceKeys(shortcuts: [Shortcut(id: 60, keyCode: 49, mods: .control),
                                                             Shortcut(id: 61, keyCode: 49, mods: [.control, .option])])

    /// З `AppleSymbolicHotKeys` (словник номер → `{enabled, value: {parameters: (символ, код клавіші, модифікатори)}}`).
    /// Номера немає — типове сполучення; вимкнене або без клавіші — пропускається.
    public static func parse(_ hotKeys: [String: Any]?) -> InputSourceKeys {
        var result: [Shortcut] = []
        for id in hotKeyIDs {
            guard let entry = hotKeys?[String(id)] as? [String: Any] else {
                result += standard.shortcuts.filter { $0.id == id }
                continue
            }
            guard (entry["enabled"] as? NSNumber)?.boolValue ?? false,
                  let value = entry["value"] as? [String: Any], let parameters = value["parameters"] as? [Any], parameters.count >= 3,
                  let code = (parameters[1] as? NSNumber)?.intValue, (0..<0xFFFF).contains(code),
                  let flags = (parameters[2] as? NSNumber)?.intValue
            else { continue }
            result.append(Shortcut(id: id, keyCode: UInt16(code), mods: mods(flags)))
        }
        return InputSourceKeys(shortcuts: result)
    }

    /// Маска модифікаторів Carbon/NSEvent (⇧ 1<<17, ⌃ 1<<18, ⌥ 1<<19, ⌘ 1<<20) → `MacMods`.
    public static func mods(_ flags: Int) -> MacMods {
        var mods: MacMods = []
        if flags & (1 << 17) != 0 { mods.insert(.shift) }
        if flags & (1 << 18) != 0 { mods.insert(.control) }
        if flags & (1 << 19) != 0 { mods.insert(.option) }
        if flags & (1 << 20) != 0 { mods.insert(.command) }
        return mods
    }

    /// Натискання — перемикання мови (модифікатори точно ті самі).
    public func matches(keyCode: UInt16, mods: MacMods) -> Bool {
        shortcuts.contains { $0.keyCode == keyCode && $0.mods == mods }
    }
}
