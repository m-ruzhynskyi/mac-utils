import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUPCStatus
import MUPower

/// Панель значка ПК: только «Свет дома» (с ДБЖ) и «Подключение к ПК» — без вкладок, общего меню и настроек Mac Utils.
/// Настройки открываются кнопками внутри разделов.
struct PCPanelView: View {
    @ObservedObject var power: PowerService
    let monitor: PCStatusMonitor
    let actions: PCStatusActions
    let openLightSettings: () -> Void
    var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            PowerSectionView(service: power, expanded: expanded, openSettings: openLightSettings)
            Rectangle().fill(Color.dsLine).frame(height: 1).accessibilityHidden(true)
            HStack {
                GroupLabel("Подключение к ПК")
                Spacer(minLength: 0)
                Button("Настройки ПК…", action: actions.openSettings).buttonStyle(.graphite(.ghost, size: .compact))
            }
            PCStatusPanel(monitor: monitor, actions: actions, showsName: false)
        }
        .padding(DS.Space.l)
        .frame(width: PCPanelController.width, alignment: .leading)
    }
}

@MainActor
final class PCPanelController {
    nonisolated static let width: CGFloat = 400
    private var popover: NSPopover?

    var isShown: Bool { popover?.isShown == true }

    func toggle(from button: NSStatusBarButton) {
        if isShown { close() } else { show(from: button) }
    }

    func show(from button: NSStatusBarButton) {
        guard !isShown, ScreenOutput.mayShow("Панель значка ПК") else { return }
        AppStatusItem.shared.closeTools()
        let view = PCPanelView(power: PowerGlue.service, monitor: PCStatusCenter.monitor, actions: actions(),
                               openLightSettings: { [weak self] in
            self?.close()
            SettingsWindowController.shared.show(section: .homeLight)
        })
        // Высота — по содержимому, но не больше экрана; дальше прокрутка.
        let height = NSHostingController(rootView: view).sizeThatFits(in: NSSize(width: Self.width, height: 10_000)).height
        let room = (button.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 700
        let size = NSSize(width: Self.width, height: min(ceil(height), room - 40))
        let controller = NSHostingController(rootView: ScrollView { view }.background(Color.dsBg))
        controller.sizingOptions = []
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.contentSize = size
        self.popover = popover
        ScreenOutput.activateApp()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        Task { await PowerGlue.service.refresh() }
    }

    func close() {
        popover?.performClose(nil)
        popover = nil
    }

    /// Действия ПК: перед стримом и настройками панель закрывается.
    private func actions() -> PCStatusActions {
        var actions = PCStatusCenter.actions
        let connect = actions.connect, settings = actions.openSettings
        actions.connect = { [weak self] preset in self?.close(); connect(preset) }
        actions.openSettings = { [weak self] in self?.close(); settings() }
        return actions
    }
}
