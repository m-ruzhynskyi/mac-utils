import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUPCRemote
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
    /// ПК на связи MU Link (этап ③): состояние и «Подключиться» по RDP. nil — без раздела (снимки старых тестов).
    var remote: PCRemoteModel?
    var closePanel: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            if let remote, !remote.pcs.isEmpty {
                PCRemoteMenuSection(model: remote, willConnect: closePanel)
                Rectangle().fill(Color.dsLine).frame(height: 1).accessibilityHidden(true)
            }
            PowerSectionView(service: power, expanded: expanded, openSettings: openLightSettings)
            Rectangle().fill(Color.dsLine).frame(height: 1).accessibilityHidden(true)
            HStack {
                GroupLabel(L("Подключение к ПК"))
                Spacer(minLength: 0)
                Button(L("Настройки ПК…"), action: actions.openSettings).buttonStyle(.graphite(.ghost, size: .compact))
            }
            PCStatusPanel(monitor: monitor, actions: actions, showsName: false)
        }
        .padding(DS.Space.l)
        .frame(width: PCPanelController.width, alignment: .leading)
    }
}

/// Содержимое поповера: прокрутка и высота того, что внутри, — по ней окно растёт и сжимается.
struct PCPanelContainer: View {
    let panel: PCPanelView
    let resized: (CGFloat) -> Void

    var body: some View {
        ScrollView {
            panel.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resized($0) }
        }
        .background(Color.dsBg)
    }
}

@MainActor
final class PCPanelController {
    nonisolated static let width: CGFloat = 400
    private var popover: NSPopover?

    /// Высота окна: по содержимому, но не больше экрана; дальше прокрутка.
    nonisolated static func height(content: CGFloat, room: CGFloat) -> CGFloat { min(ceil(content), room - 40) }

    var isShown: Bool { popover?.isShown == true }

    func toggle(from button: NSStatusBarButton) {
        if isShown { close() } else { show(from: button) }
    }

    func show(from button: NSStatusBarButton) {
        guard !isShown else { return }
        AppStatusItem.shared.closeTools()
        let remote = PCRemoteCenter.model
        let view = PCPanelView(power: PowerGlue.service, monitor: PCStatusCenter.monitor, actions: actions(),
                               openLightSettings: { [weak self] in
            self?.close()
            SettingsWindowController.shared.show(section: .homeLight)
        }, remote: remote.pcs.contains { $0.link != .notPaired || $0.host != nil } ? remote : nil,
           closePanel: { [weak self] in self?.close() })
        PCRemoteCenter.probeNow()
        let first = NSHostingController(rootView: view).sizeThatFits(in: NSSize(width: Self.width, height: 10_000)).height
        let room = (button.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 700
        let popover = NSPopover()
        // Раскрыли «7 дней» или «События», пришли данные — высота заново, в том же пределе.
        let controller = NSHostingController(rootView: PCPanelContainer(panel: view) { [weak popover] content in
            let size = NSSize(width: Self.width, height: Self.height(content: content, room: room))
            if let popover, popover.contentSize != size { popover.contentSize = size }
        })
        controller.sizingOptions = []
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.contentSize = NSSize(width: Self.width, height: Self.height(content: first, room: room))
        self.popover = popover
        if ScreenOutput.mayShow("Панель значка ПК") {
            ScreenOutput.activateApp()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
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
