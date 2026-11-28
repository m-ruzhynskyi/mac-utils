import CoreGraphics

/// Снимок экрана положен в буфер Mac (MOON-2): связка с буфером ПК (MU Link) — в приложении, без зависимости функций
/// друг от друга. Возвращает подпись тоста вместо обычной (nil — обычная).
@MainActor
package enum ScreenshotHooks {
    package static var copied: (CGImage) -> String? = { _ in nil }
}
