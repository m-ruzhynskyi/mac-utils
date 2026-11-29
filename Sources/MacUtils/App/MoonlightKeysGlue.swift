import MUAppSwitcher
import MUCore
import MULink
import MUMoonlightKeys
import MUScreenshot

/// Снимок поверх Moonlight → буфер ПК через MU Link (`.audit/mu-link-shot-hook.md`): те же методы, что у `PCClipboardSink`.
extension LinkPCClipboard: PCClipboardSink {
    /// На связи, но ПК не умеет `clip-image` (старый Mac Utils Share) — подсказать обновить его.
    var needsUpdate: Bool {
        guard case .online = LinkCenter.client.state else { return false }
        return !LinkCenter.client.capabilities.contains(LinkWire.Cap.clipImage)
    }
}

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

    /// Moonlight впереди — Tab ему: ⌥Tab уходит на ПК как Alt+Tab, переключатель Mac Utils его не открывает.
    static func frontKeepsTab() -> Bool { MoonlightSystem.frontPID != nil }

    /// Перехват Moonlight пропускает клавиши как есть: открыт переключатель программ или оверлей снимка экрана.
    static func bypass() -> Bool { AppSwitcher.shared.isActive || ScreenshotService.shared.isOverlayOpen }

    /// ⌘Tab при Moonlight впереди: переключатель Mac Utils с ⌘ (системный выключен захватом Moonlight); переключатель
    /// выключен в настройках — сразу прошлая программа Mac, как быстрый ⌘Tab.
    static func runMac(_ action: MoonlightMacAction) {
        if AppSwitcher.shared.showHoldingCommand(reverse: action.reverse) { return }
        Log.moonlight.info("клавиши Moonlight: переключатель Mac Utils выключен — прошлая программа Mac")
        MoonlightReturn.shared.activatePrevious()
    }
}
