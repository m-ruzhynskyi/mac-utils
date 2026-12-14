import AppKit
import MUCore

/// Тема интерфейса Mac Utils: «Как в системе» (по умолчанию), «Светлая» или «Тёмная».
/// Хранится в UserDefaults приложения (`Pref.themeMode`); настройки macOS не трогаем.
package enum ThemeMode: String, CaseIterable, Sendable {
    case system, light, dark

    /// Тема по умолчанию — как раньше, по системе.
    package static let `default`: ThemeMode = .system

    /// Внешний вид для `NSApp.appearance`: `nil` — следовать системе.
    package var appearanceName: NSAppearance.Name? {
        switch self {
        case .system: return nil
        case .light: return .aqua
        case .dark: return .darkAqua
        }
    }

    package var appearance: NSAppearance? { appearanceName.flatMap { NSAppearance(named: $0) } }

    /// Сохранённый выбор; нет значения или незнакомое (например, из будущей версии) — «Как в системе».
    package static func stored(in defaults: UserDefaults = .standard) -> ThemeMode {
        defaults.string(forKey: Pref.themeMode).flatMap(ThemeMode.init(rawValue:)) ?? .default
    }

    package func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Pref.themeMode)
    }
}

/// Применение темы: один внешний вид на всё приложение (`NSApp.appearance`) покрывает и AppKit-, и SwiftUI-окна,
/// панель в строке меню, редактор, плеер и оверлеи — цвета Graphite динамические и перекрашиваются сами.
@MainActor
package enum ThemeController {
    /// Сохранить выбор и сразу применить ко всем окнам.
    package static func set(_ mode: ThemeMode, defaults: UserDefaults = .standard, target: (any NSAppearanceCustomization)? = nil) {
        mode.save(to: defaults)
        apply(mode, to: target)
    }

    /// Применить сохранённый выбор (при запуске).
    package static func applyStored(defaults: UserDefaults = .standard, target: (any NSAppearanceCustomization)? = nil) {
        apply(.stored(in: defaults), to: target)
    }

    /// Выставить внешний вид; `target` — для тестов, по умолчанию — приложение.
    package static func apply(_ mode: ThemeMode, to target: (any NSAppearanceCustomization)? = nil) {
        var customizable: any NSAppearanceCustomization
        if let target { customizable = target } else if let app = NSApp { customizable = app } else { return }
        customizable.appearance = mode.appearance
    }
}
