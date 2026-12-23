import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUWellbeing
import MUScreenshot
import MUHiddenScreen
import MUWindowSnap
import MUL10n

/// Значок Mac Utils в строке меню: клик — панель «Инструменты» со вкладками
/// прямо под значком (настройки и выход — в её шапке). Можно выключить в настройках.
@MainActor
final class AppStatusItem: NSObject {
    static let shared = AppStatusItem()

    private var item: NSStatusItem?
    private var popover: NSPopover?
    private var keepAwakeObserver: NSObjectProtocol?
    private var languageObserver: NSObjectProtocol?

    func sync() {
        if UserDefaults.standard.bool(forKey: Pref.menuBarIcon) {
            guard item == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.autosaveName = "MacUtilsAppIcon"
            if let button = item.button {
                let image = NSImage(systemSymbolName: "wrench.and.screwdriver", accessibilityDescription: "Mac Utils")
                image?.isTemplate = true
                button.image = image
                button.toolTip = L("Mac Utils — инструменты (⌥-клик — в окне)")
                button.setAccessibilityLabel(L("Mac Utils — инструменты"))
                button.target = self
                button.action = #selector(clicked)
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            }
            self.item = item
            if keepAwakeObserver == nil {
                keepAwakeObserver = NotificationCenter.default.addObserver(forName: .keepAwakeChanged, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { AppStatusItem.shared.updateIcon() }
                }
            }
            // Подсказка и подпись значка — на новом языке сразу после смены.
            if languageObserver == nil {
                languageObserver = NotificationCenter.default.addObserver(forName: .appLanguageChanged, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { AppStatusItem.shared.updateIcon() }
                }
            }
            updateIcon()
        } else if let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
    }

    /// ⌥-клик по значку открывает полное окно вместо панели.
    nonisolated static func opensWindow(modifiers: NSEvent.ModifierFlags) -> Bool {
        modifiers.intersection(.deviceIndependentFlagsMask).contains(.option)
    }

    /// «Не засыпать» включено — на значке чашка и подсказка; иначе обычный значок.
    func updateIcon() {
        guard let button = item?.button else { return }
        let active = KeepAwake.shared.isActive
        let image = NSImage(systemSymbolName: active ? "cup.and.saucer.fill" : "wrench.and.screwdriver",
                            accessibilityDescription: active ? L("Mac Utils: не засыпать включено") : "Mac Utils")
        image?.isTemplate = true
        button.image = image
        button.toolTip = active ? L("Mac Utils — не засыпать включено (правая кнопка — меню)") : L("Mac Utils — инструменты (⌥-клик — в окне, правая кнопка — меню)")
        button.setAccessibilityLabel(active ? L("Mac Utils — не засыпать включено") : L("Mac Utils — инструменты"))
    }

    /// Меню значка (правая кнопка или ⌃-клик): включённые функции по категориям (`StatusMenu`).
    private func showMenu() {
        closeTools()
        item?.menu = StatusMenu.build()
        item?.button?.performClick(nil)
        item?.menu = nil
    }

    /// «Открыть панель» из меню: под значком, а если значка нет — окном.
    func openPanelOrWindow() {
        if !showTools() { ToolsWindowController.shared.show() }
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || (event?.modifierFlags.contains(.control) == true) {
            showMenu()
        } else if Self.opensWindow(modifiers: NSEvent.modifierFlags) {
            ToolsWindowController.shared.showWindow()
        } else if popover?.isShown == true {
            closeTools()
        } else {
            _ = showTools()
        }
    }

    /// Показывает панель инструментов под значком; false — значка нет.
    func showTools() -> Bool {
        guard let button = item?.button else { return false }
        show(from: button)
        return true
    }

    private func show(from button: NSStatusBarButton) {
        let popover = self.popover ?? makePopover()
        if !popover.isShown, ScreenOutput.mayShow("Панель в строке меню") {
            WindowPin.shared.panelWillOpen()
            ScreenOutput.activateApp()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func closeTools() {
        popover?.performClose(nil)
    }

    private func makePopover() -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        let controller = NSHostingController(rootView: ToolsView(inPopover: true)
            .followsAppLanguage()
            .frame(width: DS.Size.popover.width, height: DS.Size.popover.height)
            .clipped())
        // Размер задаёт поповер, а не «идеальный» размер содержимого: иначе широкий вид внутри раздувал поповер,
        // и справа за фоном оставалась тёмная полоса.
        controller.sizingOptions = []
        popover.contentViewController = controller
        popover.contentSize = DS.Size.popover
        self.popover = popover
        return popover
    }
}
