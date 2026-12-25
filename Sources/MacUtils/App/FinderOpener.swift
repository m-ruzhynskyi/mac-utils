import AppKit
import Carbon.HIToolbox
import MUCore
import MUCutPaste
import MUDesign
import MUMoonlightKeys
import MUTextEditor

/// «Открыть Finder» (⌘E, как Win+E в Windows): каждый раз новое окно, впереди остальных. Свёрнутые окна не трогаются.
@MainActor
enum FinderOpener {
    /// Программы с экраном ПК: пока одна из них впереди, сочетание снято — клавиша идёт на ПК (в Moonlight ⌘E — это Win+E).
    static let remoteApps = StreamApps.all.union(WindowsAppKeys.bundleIDs)

    /// Кому сейчас оставить клавишу: экрану ПК — любую, своему редактору — его ⌘E («по центру», как в Word).
    static func standsAside(front: String?, editorIsKey: Bool, combo: LayoutHotKey) -> Bool {
        if let front, remoteApps.contains(front) { return true }
        return editorIsKey && combo == HotKeyAction.openFinder.defaultCombo
    }

    /// Программа впереди — из уведомления о её активации (`watchFront`).
    private static var front: String?
    private static var observers: [NSObjectProtocol] = []

    /// Следить, кто впереди: сменилась программа или ключевое окно Mac Utils — снять сочетание или вернуть.
    static func watchFront() {
        guard observers.isEmpty else { return }
        front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
                let bundle = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                MainActor.assumeIsolated {
                    front = bundle
                    syncHotKey()
                }
            })
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                // Следующим проходом: окно уже точно стало ключевым или перестало им быть.
                DispatchQueue.main.async { MainActor.assumeIsolated { syncHotKey() } }
            })
        }
    }

    static func syncHotKey() {
        syncHotKey(center: .shared, defaults: .standard, front: front, editorIsKey: EditorWindowController.shared.isKey,
                   allowed: { FeatureGlue.catalog.allowsHotKey($0.hotKeyID) })
    }

    /// Сочетание стоит, пока включён переключатель на странице «Горячие клавиши», ⌘E не отдано другому действию Mac Utils
    /// и впереди нет программы, которой клавиша нужнее.
    static func syncHotKey(center: HotKeyCenter, defaults: UserDefaults, front: String?, editorIsKey: Bool = false,
                           allowed: (HotKeyAction) -> Bool = { _ in true }) {
        guard HotKeyRegistry.isSwitchedOn(.openFinder, defaults: defaults),
              HotKeyRegistry.yieldsTo(.openFinder, defaults: defaults, allowed: allowed) == nil,
              !standsAside(front: front, editorIsKey: editorIsKey, combo: HotKeyRegistry.combo(for: .openFinder, defaults: defaults)) else {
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
