import AppKit
import Carbon.HIToolbox
import MUCore
import MUCutPaste
import MUDesign

/// «Открыть Finder» (⌘E, как Win+E в Windows): каждый раз новое окно, впереди остальных. Свёрнутые окна не трогаются.
@MainActor
enum FinderOpener {
    /// Сочетание стоит, пока включён переключатель на странице «Горячие клавиши» и ⌘E не отдано другому действию Mac Utils.
    static func syncHotKey(center custom: HotKeyCenter? = nil, defaults: UserDefaults = .standard) {
        let center = custom ?? .shared
        guard HotKeyRegistry.isSwitchedOn(.openFinder, defaults: defaults),
              HotKeyRegistry.yieldsTo(.openFinder, defaults: defaults) == nil else {
            center.unregister(id: HotKeyID.openFinder)
            return
        }
        center.register(id: HotKeyID.openFinder, keyCode: kVK_ANSI_E, modifiers: cmdKey) {
            AppAction(hotKey: .openFinder).run()
        }
    }

    /// Тесты подменяют: настоящий Finder в них не трогается.
    nonisolated(unsafe) static var newWindow: @Sendable () -> String? = {
        if case .failure(let message) = FinderScript.newWindow() { return message }
        return nil
    }
    static var openHome: () -> Void = { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser) }
    static var showError: (String) -> Void = { Toast.show($0, symbol: "exclamationmark.triangle.fill", tint: .orange) }

    private static let worker = DispatchQueue(label: "mac-utils.finder-window", qos: .userInitiated)
    private(set) static var isBusy = false

    /// Finder отвечает не сразу (в первый раз macOS ещё и спрашивает разрешение), поэтому не на главном потоке; пока ответа нет,
    /// новые нажатия не копятся. Нет разрешения — открываем домашнюю папку обычным способом и говорим, что разрешить.
    static func open() {
        guard !isBusy else { return }
        isBusy = true
        let make = newWindow
        worker.async {
            let problem = make()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    isBusy = false
                    guard let problem else { return }
                    openHome()
                    showError(problem)
                }
            }
        }
    }
}
