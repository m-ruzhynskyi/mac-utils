import MUMoonlightKeys

/// Снимок поверх Moonlight → буфер ПК через MU Link (`.audit/mu-link-shot-hook.md`): те же методы, что у `PCClipboardSink`.
extension LinkPCClipboard: PCClipboardSink {}

/// Связка клавиатуры Moonlight с приложением: все горячие клавиши Mac Utils (текущие значения из настроек) —
/// вне замен и на ПК не уходят.
@MainActor
enum MoonlightKeysGlue {
    static func reservedKeys() -> [MoonlightReservedKey] {
        HotKeyAction.allCases.map { action in
            let combo = HotKeyRegistry.combo(for: action)
            return MoonlightReservedKey(id: action.hotKeyID, keyCode: combo.keyCode, carbonModifiers: combo.modifiers)
        }
    }
}
