import AppKit
import MUCore

/// Прозрачная панель «Зимы» на весь экран: клики проходят насквозь, фокус не берёт, есть во всех Spaces и над
/// полноэкранными окнами, уровень чуть выше строки меню и Дока, но ниже выпадающих меню (ТЗ 4.1).
/// По умолчанию скрыта от захвата экрана (`sharingType = .none`).
package final class WinterOverlayPanel: NSPanel {
    /// Уровень: строка меню + 1 (= уровень значков строки меню). Выпадающие меню (`.popUpMenu`) остаются выше.
    package static let level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)

    package init(frame: NSRect, showInCapture: Bool) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = Self.level
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        isMovable = false
        isExcludedFromWindowsMenu = true
        setCapture(visible: showInCapture)
    }

    /// Видна ли зима на снимках, записи и в трансляции. Видна — заголовок-метка для записи экрана Mac Utils,
    /// которая иначе не снимает окна своего приложения.
    /// macOS (проверено на 27.2) не возвращает окно из `.none` обратно в `.readOnly`: тогда панель надо пересоздать.
    /// Возвращает, удалось ли применить.
    @discardableResult
    package func setCapture(visible: Bool) -> Bool {
        sharingType = visible ? .readOnly : .none
        title = visible ? RecordingWindow.title : "Mac Utils Winter"
        return isCaptureVisible == visible
    }

    /// Попадает ли панель в захват экрана.
    package var isCaptureVisible: Bool { sharingType != .none }

    override package var canBecomeKey: Bool { false }
    override package var canBecomeMain: Bool { false }
}
