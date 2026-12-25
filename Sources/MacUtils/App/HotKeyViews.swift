import Carbon.HIToolbox
import SwiftUI
import MUCore
import MUDesign
import MUTextEditor

/// Виды сочетаний из реестра: компоненты оформления клавиш не знают о каталоге действий.
extension Keycap {
    /// Сочетание действия из реестра: после переназначения показывается новое.
    init(action: HotKeyAction, compact: Bool = false, onPanel: Bool = false) {
        self.init(resolving: { HotKeyRegistry.combo(for: action).keys }, compact: compact, onPanel: onPanel)
    }
}

extension LayoutHotKey {
    /// Словами, как на клавишах: «Control + Option + Command + U».
    var spelled: String {
        let names = [(controlKey, "Control"), (optionKey, "Option"), (shiftKey, "Shift"), (cmdKey, "Command")]
        return (names.filter { modifiers & $0.0 != 0 }.map(\.1) + [keys.last ?? ""]).joined(separator: " + ")
    }
}

extension ShortcutHintRow {
    init(action: HotKeyAction, text: String) { self.init(keycap: Keycap(action: action, compact: true), text: text) }
}

extension HintRow {
    init(action: HotKeyAction, text: String) { self.init(keycap: Keycap(action: action, compact: true), text: text) }
}

extension KeyRow {
    init(_ title: String, action: HotKeyAction) { self.init(title, keycap: Keycap(action: action)) }
}
