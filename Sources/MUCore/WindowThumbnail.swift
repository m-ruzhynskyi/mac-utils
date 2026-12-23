import CoreGraphics
import ScreenCaptureKit

/// Разовый снимок одного окна для превью (переключатель, Dock). Нужна «Запись экрана».
package enum WindowThumbnail {
    /// `maxSide` — длинная сторона в pt; пикселей вдвое больше.
    package static func capture(_ window: SCWindow, maxSide: CGFloat = 480) async -> CGImage? {
        let size = pixelSize(window.frame.size, maxSide: maxSide)
        let config = SCStreamConfiguration()
        config.width = size.width
        config.height = size.height
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window),
                                                           configuration: config)
    }

    package static func pixelSize(_ size: CGSize, maxSide: CGFloat) -> (width: Int, height: Int) {
        let scale = min(1, maxSide / max(size.width, size.height, 1)) * 2
        return (max(1, Int(size.width * scale)), max(1, Int(size.height * scale)))
    }
}
