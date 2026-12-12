import AppKit
import MUCore
import MUMoonlightKeys
import MUPCRemote
import MUWindowsAppQuiet

/// «Подключиться» в Windows App: обычное открытие или «Подключаться без окна Windows App» (winapp-hidden-1212).
/// Без «Универсального доступа» окно Connection Center не закрыть — тогда как обычно (строка настройки говорит почему).
struct WindowsAppOpener: RDPOpening {
    private let plain = WindowsApp()

    var isInstalled: Bool { plain.isInstalled }

    /// Настройка включена и доступ есть: открывать без окна Windows App.
    static func hidesWindow(enabled: Bool, accessibility: Bool) -> Bool { enabled && accessibility }

    @MainActor func open(_ file: URL) -> Bool {
        let hides = Self.hidesWindow(enabled: UserDefaults.standard.bool(forKey: Pref.windowsAppHidden), accessibility: Permissions.accessibility)
        guard hides, let appURL = plain.applicationURL else { return plain.open(file) }
        let quiet = WindowsAppQuiet.shared
        // Заголовки окон самого Windows App — те же, что у «Клавиатуры Mac в Windows App» (модули друг от друга не зависят).
        quiet.classifier = WindowsAppWindowClassifier(ownTitles: WindowsAppKeys.ownWindowTitles)
        quiet.open(file, appURL: appURL, bundleIDs: WindowsApp.bundleIDs) { [plain] in _ = plain.open(file) }
        return true
    }
}
