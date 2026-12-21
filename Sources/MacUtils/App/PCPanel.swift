import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUPCRemote
import MUPCStatus
import MUPower

/// Панель значка ПК (winapp-hidden-1212, вариант 1): вкладки «ПК | Свет», последняя запоминается; точка на неактивной
/// вкладке — там важное. «ПК» — одна карточка на каждый ПК: состояние (у ПК из Moonlight — монитор Moonlight), ДБЖ,
/// «Подключиться» с экраном RDP, «Рабочий стол ▾», «Разбудить» (если включено в Параметрах); бывший раздел «Подключение к ПК» влит туда же.
/// «Свет» — раздел «Свет дома» как был. Без общего меню и настроек Mac Utils: настройки — кнопками внутри вкладок.
struct PCPanelView: View {
    @ObservedObject var power: PowerService
    @ObservedObject var monitor: PCStatusMonitor
    let actions: PCStatusActions
    let openLightSettings: () -> Void
    var expanded = false
    /// ПК на связи MU Link (этап ③): состояние и «Подключиться» по RDP. nil — только Moonlight (старый блок).
    var remote: PCRemoteModel?
    var closePanel: () -> Void = {}
    /// Вкладка для снимков и тестов; nil — последняя выбранная.
    var tab: PCPanelTab?
    /// Часы для снимков; nil — настоящее время.
    var clock: (() -> Date)?

    @AppStorage(Pref.pcPanelTab) private var storedTab = PCPanelTab.pc.rawValue
    @AppStorage(Pref.windowsAppHidden) private var hidesWindowsApp = false
    @AppStorage(Pref.pcShowWake) private var showsWake = false

    private var selected: PCPanelTab { tab ?? PCPanelTab.stored(storedTab) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            PCPanelTabBar(selected: selected, dots: dots) { storedTab = $0.rawValue }
            switch selected {
            case .pc: pcTab
            case .light: PowerSectionView(service: power, expanded: expanded, openSettings: openLightSettings)
            }
        }
        .padding(DS.Space.l)
        .frame(width: PCPanelController.width, alignment: .leading)
    }

    private var dots: [PCPanelTab: PCPanelDot] {
        var dots: [PCPanelTab: PCPanelDot] = [:]
        dots[.light] = PCPanelRules.lightDot(phase: power.phase, nextOutage: PowerModel.nextOutage(power.schedule, after: power.now)?.start,
                                             now: power.now)
        dots[.pc] = PCPanelRules.pcDot(remote?.pcs ?? [], now: clock?() ?? Date())
        return dots
    }

    @ViewBuilder private var pcTab: some View {
        if let remote, !remote.pcs.isEmpty {
            // Длительности («в сети 3 ч») — раз в 30 с, как в прежнем блоке Moonlight.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let date = clock?() ?? context.date
                let moonlightID = PCPanelRules.moonlightPC(remote.pcs, targetHost: monitor.target?.host,
                                                           aliases: monitor.target.map { MoonlightPrefs.aliases(of: $0.host) } ?? [])
                PCRemoteMenuSection(model: remote, now: { date }, willConnect: closePanel, showsTitle: false,
                                    status: { pc in
                                        guard pc.id == moonlightID else { return nil }
                                        return PCPanelRules.moonlightStatus(state: monitor.state, headline: monitor.headline,
                                                                            detail: monitor.detail, pc: pc, now: date)
                                    },
                                    extra: { pc in desktopButton(pc, moonlightID: moonlightID) },
                                    hidesWindowsApp: $hidesWindowsApp, showsWake: showsWake)
            }
        } else {
            PCStatusPanel(monitor: monitor, actions: actions, showsName: true)
        }
        HStack {
            Spacer(minLength: 0)
            Button(L("Настройки ПК…"), action: actions.openSettings).buttonStyle(.graphite(.ghost, size: .compact))
        }
    }

    /// «Рабочий стол ▾» у каждого ПК с адресом (pc-row-desk-1221): основной — как раньше, через монитор Moonlight;
    /// другой — по своему адресу, тем, что выбрано в «Чем открывать». RDP недоступен — кнопка главная.
    private func desktopButton(_ pc: PCRemoteInfo, moonlightID: String?) -> AnyView? {
        guard let row = PCPanelRules.desktopRow(pc, moonlightID: moonlightID) else { return nil }
        let prominent = PCRemoteMenuSection.desktopLeads(pc, hasDesktop: true)
        switch row {
        case .main:
            return AnyView(PCDesktopButton(monitor: monitor, actions: actions, prominent: prominent))
        case .other(let target):
            guard let connectPC = actions.connectPC else { return nil }
            return AnyView(PCDesktopButton(monitor: monitor, actions: actions, prominent: prominent, pc: target,
                                           reachable: pc.isReachable, launch: { connectPC(target, $0) }))
        }
    }
}

/// Вкладки «ПК | Свет»: сегменты во всю ширину, точка на неактивной вкладке.
struct PCPanelTabBar: View {
    let selected: PCPanelTab
    let dots: [PCPanelTab: PCPanelDot]
    let select: (PCPanelTab) -> Void

    var body: some View {
        HStack(spacing: 3) {
            ForEach(PCPanelTab.allCases, id: \.self) { tab in
                Button { select(tab) } label: {
                    HStack(spacing: 6) {
                        Text(tab.title).font(DS.Font.bodyStrong)
                        if tab != selected, let dot = dots[tab] {
                            Circle().fill(dot == .bad ? Color.dsRec : Color(nsColor: DS.Palette.warn))
                                .frame(width: 7, height: 7)
                                .accessibilityLabel(dot == .bad ? L("важное") : L("внимание"))
                        }
                    }
                    .foregroundStyle(tab == selected ? Color.dsText : Color.dsMute)
                    .frame(maxWidth: .infinity, minHeight: 26)
                    .background {
                        if tab == selected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.dsPanel)
                                .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.dsField, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.dsLine, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Вкладки"))
    }
}

/// «Рабочий стол ▾» в карточке ПК — бывшая «Moonlight ▾»: нажатие — рабочий стол ПК с выбранным пресетом тем, что
/// выбрано в Параметрах («Чем открывать»: встроенный или Moonlight — выбора в строке нет, решение 21.12),
/// стрелка — только пресет (как чип: ПК на связи — сразу открыть). У основного ПК (`pc == nil`) готовность — по монитору
/// Moonlight, сочетание ⌃⌥⌘W в подсказке; у другого — по его строке (MU Link или порт RDP), без сочетания.
struct PCDesktopButton: View {
    @ObservedObject var monitor: PCStatusMonitor
    let actions: PCStatusActions
    /// RDP у ПК недоступен — кнопка главная (зелёная).
    var prominent = false
    /// Другой ПК из списка; nil — основной.
    var pc: PCTarget?
    var reachable = false
    /// Открыть с пресетом; nil — `actions.connect` (основной ПК).
    var launch: ((MoonlightPreset) -> Void)?

    private var open: (MoonlightPreset) -> Void { launch ?? actions.connect }
    private var canConnect: Bool { pc == nil ? monitor.state.canConnect : reachable }
    private var help: String {
        guard canConnect else { return pc == nil ? monitor.headline : L("ПК не в сети") }
        guard let pc else { return [actions.connectTitle, actions.connectKey].compactMap { $0 }.joined(separator: " — ") }
        return L("Рабочий стол ПК «%@»", pc.name)
    }

    var body: some View {
        let selected = monitor.selectedPreset.id
        // Как «Подключиться» + «Весь экран Retina ⌄»: кнопка — стрим, отдельная стрелка — пресеты (одним нажатием,
        // а не долгим, как у Menu с primaryAction). ПК не готов — кнопка неактивна, пресет выбрать можно.
        HStack(spacing: 2) {
            Button(L("Рабочий стол")) { open(monitor.selectedPreset) }
                .buttonStyle(.graphite(prominent && canConnect ? .primary : .secondary, size: .compact))
                .fixedSize()
                .disabled(!canConnect)
                .help(help)
                .accessibilityLabel(pc.map { L("Рабочий стол ПК «%@»", $0.name) } ?? actions.connectTitle)
            Menu {
                ForEach(monitor.presets) { preset in
                    let title = "\(preset.name) · \(preset.width)×\(preset.height) · \(preset.fps)"
                    Button(preset.id == selected ? "✓ \(title)" : title) {
                        monitor.select(preset)
                        if canConnect { open(preset) }
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .font(DS.Font.rowSub)
            .help(L("Пресет рабочего стола: %@", monitor.selectedPreset.name))
            .accessibilityLabel(L("Пресет рабочего стола"))
        }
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
        let connect = actions.connect, settings = actions.openSettings, connectPC = actions.connectPC
        actions.connect = { [weak self] preset in self?.close(); connect(preset) }
        if let connectPC { actions.connectPC = { [weak self] pc, preset in self?.close(); connectPC(pc, preset) } }
        actions.openSettings = { [weak self] in self?.close(); settings() }
        return actions
    }
}
