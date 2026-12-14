import Foundation

/// Тема macOS (светлая/тёмная) — только чтение. Нужна там, где мы рисуем поверх чужого содержимого или вокруг него
/// (снег «Зимы» на окнах других программ, рамка снимка): оно в теме системы, а не в теме Mac Utils.
/// `NSApp.effectiveAppearance` для этого не годится: его меняет выбор темы в настройках (`ThemeController`).
/// Ничего не пишет и системные настройки не меняет: читает `AppleInterfaceStyle`, слушает `AppleInterfaceThemeChangedNotification`.
package enum SystemAppearance {
    /// Ключ глобальных настроек macOS: «Dark» в тёмной теме, отсутствует в светлой.
    package static let styleKey = "AppleInterfaceStyle"
    /// Распределённое уведомление macOS о смене темы (в том числе автоматической, по расписанию).
    package static let changedNotification = Notification.Name("AppleInterfaceThemeChangedNotification")

    /// Тёмная ли тема системы сейчас.
    package static func isDark(defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: styleKey)?.caseInsensitiveCompare("Dark") == .orderedSame
    }

    /// Вызывать `handler` (на главной очереди) при смене темы системы. К моменту вызова настройка уже обновилась.
    /// Вернуть наблюдателя в `stopObserving`.
    package static func observe(center: NotificationCenter = DistributedNotificationCenter.default(),
                                handler: @escaping @Sendable () -> Void) -> NSObjectProtocol {
        center.addObserver(forName: changedNotification, object: nil, queue: .main) { _ in
            // Уведомление приходит чуть раньше, чем обновляется AppleInterfaceStyle: читаем на следующем витке.
            DispatchQueue.main.async(execute: handler)
        }
    }

    package static func stopObserving(_ token: NSObjectProtocol, center: NotificationCenter = DistributedNotificationCenter.default()) {
        center.removeObserver(token)
    }
}
