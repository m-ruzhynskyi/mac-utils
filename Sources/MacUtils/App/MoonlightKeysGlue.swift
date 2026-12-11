import AppKit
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

    /// Снимок над Moonlight (ревью #240, «Главный риск»): moonlight-qt на весь экран при потере фокуса мышь сам не отпускает
    /// (`notifyFocusLost` пропускает полноэкранное окно), но SDL 3 под ним отпускает: окно Moonlight перестаёт быть ключевым →
    /// `SDL_SetKeyboardFocus(NULL)` → относительный режим выключен (`CGAssociateMouseAndMouseCursorPosition(YES)`,
    /// `[NSCursor unhide]`), а когда окно снова ключевое — включается сам. Неактивирующий оверлей забирает ключевой статус,
    /// не активируя Mac Utils. Для живой проверки — в журнал: стал ли оверлей ключевым и где курсор через 0,3 и 1,5 с
    /// (мышь двигали, а точка та же — Moonlight держит мышь).
    static func overlayShown() {
        guard MoonlightSystem.frontPID != nil else { return }
        for delay in [0.3, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                let line = overlayLine(after: delay, key: NSApp.keyWindow != nil, cursor: NSEvent.mouseLocation)
                Log.moonlight.info("\(line, privacy: .public)")
            }
        }
    }

    static func overlayLine(after delay: Double, key: Bool, cursor: NSPoint) -> String {
        "снимок над Moonlight, через \(delay) с: оверлей \(key ? "ключевой" : "НЕ ключевой (Moonlight может держать мышь)"), курсор \(Int(cursor.x)),\(Int(cursor.y))"
    }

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

/// Связка клавиатуры Windows App (этап ④) с приложением.
@MainActor
enum WindowsAppKeysGlue {
    /// ⌘Tab при Windows App впереди: переключатель Mac Utils; выключен — спрятать Windows App (впереди прошлая программа).
    static func runMac(_ action: MoonlightMacAction) {
        if AppSwitcher.shared.showHoldingCommand(reverse: action.reverse) { return }
        Log.moonlight.info("клавиши Windows App: переключатель Mac Utils выключен — Windows App спрятан")
        NSWorkspace.shared.frontmostApplication.flatMap { WindowsAppKeys.bundleIDs.contains($0.bundleIdentifier ?? "") ? $0 : nil }?.hide()
    }
}
