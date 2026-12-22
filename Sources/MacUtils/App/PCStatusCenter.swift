import AppKit
import Combine
import MUCore
import MUDesign
import MULink
import MUPCRemote
import MUPCStatus
import SwiftUI

/// ПК в строке меню (MOON-3) в приложении: монитор `MUPCStatus`, значок с точкой и его панель, вкладка «ПК» поповера, окна о ПК,
/// «Подключить в Moonlight». Сведения MU Link (на связи, пинг, аптайм, ДБЖ, имя ПК) — от клиента того ПК списка, чей
/// адрес проверяет монитор (`linkID`), иначе от первого (`LinkCenter.client`); чужой ПК монитор и сам отбросит.
@MainActor
enum PCStatusCenter {
    /// Под тестами настройки Moonlight не читаются: в снимках интерфейса не должно быть адреса ПК этого Mac.
    static let monitor = PCStatusMonitor(moonlight: AppEnvironment.isRunningTests ? { _ in nil } : MoonlightPrefs.system,
                                         log: { Log.pcStatus.info("\($0, privacy: .public)") })
    private static let item = PCStatusItem(monitor: monitor)
    private static var observers: Set<AnyCancellable> = []
    private static let panel = PCPanelController()

    /// Подпись про свет дома у значка ПК.
    static func lightChanged(_ extra: PCStatusItemExtra?) { item.extra = extra }

    /// Панель значка ПК (из окна уведомления о свете).
    static func showPanel() {
        if let button = item.button { panel.show(from: button) }
        else { SettingsWindowController.shared.show(section: .homeLight) }
    }
    private static var wakeObserver: NSObjectProtocol?
    private static var sleepObserver: NSObjectProtocol?

    static var actions: PCStatusActions {
        PCDesktopCenter.statusActions(openSettings: {
            AppStatusItem.shared.closeTools()
            SettingsWindowController.shared.show(section: .pc)
        })
    }

    /// Запуск приложения: проверки (если адрес ПК известен — сразу, иначе ждём адреса), значок, окна.
    static func start() {
        relink()
        monitor.$target
            .receive(on: RunLoop.main)
            .sink { target in MainActor.assumeIsolated { if target != nil { addPanelTabOnce() }; relink() } }
            .store(in: &observers)
        // Список ПК (адреса пар) пришёл или поменялся — может найтись строка с адресом монитора.
        PCRemoteCenter.model.$pcs
            .map { $0.map { "\($0.id)=\($0.host ?? "")" } }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { _ in MainActor.assumeIsolated { relink() } }
            .store(in: &observers)
        monitor.onEvent = { event, target in show(event, target: target) }
        item.onClick = { button in panel.toggle(from: button) }
        // Сон: проверки на паузу; пробуждение — сначала проверка, время сна не считается тишиной ПК.
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { monitor.sleep() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { monitor.wake() }
        }
        monitor.start()
        item.start()
        PowerGlue.start()
    }

    static func stop() {
        follower.stop()
        monitor.stop()
        PowerGlue.stop()
        panel.close()
        item.stop()
        observers.removeAll()
        for observer in [wakeObserver, sleepObserver].compactMap({ $0 }) { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        wakeObserver = nil
        sleepObserver = nil
    }

    /// Подписка монитора на MU Link одного ПК списка; сменился ПК — на новый, старая отменяется.
    private static let follower = LinkFollower { id in
        let client = PCRemoteCenter.client(for: id)
        Log.pcStatus.info("монитор ПК: MU Link — \(id == LinkRoster.mainID ? "первый ПК" : "ПК списка", privacy: .public)")  // l10n: data — строка журнала
        return client.$state.combineLatest(client.$status, client.$pair)
            .receive(on: RunLoop.main)
            .sink { state, status, pair in
                MainActor.assumeIsolated { monitor.noteLink(snapshot(state: state, status: status, pair: pair)) }
            }
    }

    /// Чей MU Link слушает монитор: ПК списка с адресом монитора (или его другим адресом в Moonlight), иначе первый.
    /// У владельца адрес монитора — ptah из Moonlight, а первый ПК — «PC»: раньше имя и пинг брались от «PC».
    /// Адрес взят из самого MU Link (ни вручную, ни из Moonlight) — всегда первый ПК: иначе основной ПК зависел бы от того,
    /// кого слушали до этого.
    static func linkID(target: PCTarget?, pcs: [PCRemoteInfo], aliases: (String) -> [String]) -> String {
        guard let target, target.source != .link,
              let id = PCPanelRules.rosterPC(pcs, host: target.host, aliases: aliases(target.host)) else { return LinkRoster.mainID }
        return id
    }

    /// Подписать монитор на MU Link нужного ПК (сменился — на новый).
    private static func relink() {
        follower.follow(linkID(target: monitor.target, pcs: PCRemoteCenter.model.pcs, aliases: monitor.aliases(of:)))
    }

    /// Что сказать о ПК от MU Link. Имя — только своё («Переименовать») или от ПК; «ПК» по умолчанию сюда не идёт.
    static func snapshot(state: LinkClient.State, status: LinkStatus?, pair: LinkPair?) -> PCLinkSnapshot {
        var s = PCLinkSnapshot(host: pair?.host)
        if let pair {
            let custom = pair.customName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            s.name = !custom.isEmpty ? custom : (pair.pcName.isEmpty ? nil : pair.pcName)
        }
        if case let .online(ping) = state {
            s.online = true
            s.pingMs = ping
            s.uptime = status?.uptime
            s.power = status.flatMap { powerText($0.power) }
        }
        return s
    }

    static func powerText(_ p: LinkPower) -> String? {
        switch p.source {
        case .ac: return L("от сети")
        case .battery: return p.percent.map { L("от батареи %lld %%", $0) } ?? L("от батареи")
        case .unknown: return nil
        }
    }

    // MARK: - Окна о ПК

    private static func show(_ event: PCEvent, target: PCTarget) {
        // ПК пропал — зависшее окно Moonlight закрыть (MOON-6, «Закрывать зависший стрим»).
        if case .gone = event { PCDesktopCenter.pcGone() }
        let autoConnect = PCStatusPrefs.bool(PCStatusPrefs.autoConnect, default: false)
        if case .back = event, autoConnect {
            Log.pcStatus.info("ПК вернулся — переподключаю Moonlight (настройка «Переподключать сам»)")
            connect(monitor.selectedPreset)
        }
        guard PCStatusPrefs.bool(PCStatusPrefs.notify, default: true) else { return }
        // Этот ПК выключают, усыпляют или перезагружают с этого Mac (§6.8): «пропал» и «вернулся» — по нашей же команде,
        // о них говорит строка ПК и свой тост «снова в сети». Только недолго и только о нём (`PCPowerTracker.quiet`).
        if muted(event, target: target) {
            Log.pcStatus.info("ПК: \(String(describing: event), privacy: .public) после команды питания с Mac — без тоста")
            return
        }
        let notice = PCNotice.text(event, name: target.name, tailscaleKnown: monitor.lastProbe?.tailscale != nil || TailscaleCLI().isInstalled)
        let tint: Color = notice.tone == .success ? .green : .orange
        if notice.offersConnect, !autoConnect {
            Toast.show(notice.title, symbol: notice.symbol, tint: tint,
                       action: Toast.Action(title: L("Подключить")) { connect(monitor.selectedPreset) },
                       detail: notice.detail, secondary: Toast.Action(title: L("Позже")) {}, duration: 12)
        } else {
            Toast.show(autoConnect && notice.offersConnect ? L("%@ — подключаю Moonlight", notice.title) : notice.title,
                       symbol: notice.symbol, tint: tint, detail: notice.detail, duration: 8)
        }
    }

    /// Тост о ПК не нужен: ПК, за которым следит Moonlight (`target`), пропадает по команде с этого Mac.
    static func muted(_ event: PCEvent, target: PCTarget) -> Bool {
        PCRemotePower.silencesMoonlight(event, target: target, pcs: PCRemoteCenter.model.pcs)
    }

    // MARK: - Подключить в Moonlight

    /// «Рабочий стол ПК» (MOON-6): Moonlight с пресетом на нужном мониторе; уже открыт — вперёд.
    static func connect(_ preset: MoonlightPreset) {
        PCDesktopCenter.open(preset)
    }

    // MARK: - Вкладка «ПК» и самопроверка

    /// Вкладка «ПК» в поповере — один раз, первой, когда адрес ПК стал известен.
    static func addPanelTabOnce(defaults: UserDefaults = .standard) {
        let flag = "pcStatus.panelTabAdded"
        guard !defaults.bool(forKey: flag) else { return }
        defaults.set(true, forKey: flag)
        var tabs = (defaults.string(forKey: Pref.toolsPanelTabs) ?? PanelTabs.defaultValue).split(separator: ",").map(String.init)
        guard !tabs.contains(SettingsSection.pc.rawValue) else { return }
        tabs.insert(SettingsSection.pc.rawValue, at: 0)
        defaults.set(tabs.joined(separator: ","), forKey: Pref.toolsPanelTabs)
    }

    /// `--pc-status-selftest`: адрес, одна TCP-проверка, Tailscale, команда «Подключить» (не выполняется) — в журнал и в
    /// stdout, затем выход. Вызывается из `main.swift` до запуска приложения: без значков, горячих клавиш и перехватов,
    /// запущенный Mac Utils не трогается.
    static func runSelfTestAndExitIfRequested() {
        guard CommandLine.arguments.contains(PCStatusSelfTest.flag) else { return }
        Task { @MainActor in
            let network = MacNetworkMonitor()
            network.start()
            try? await Task.sleep(nanoseconds: 500_000_000)
            let report = await PCStatusSelfTest.run(monitor: monitor, macOnline: network.isOnline,
                                                    log: { Log.pcStatus.info("\($0, privacy: .private)") })
            for line in report.lines { print(line) }
            fflush(stdout)
            exit(0)
        }
        RunLoop.main.run()
    }
}

/// Подписка на MU Link одного ПК списка: `follow` того же ПК — ничего, другого — новая подписка, прежняя отменяется;
/// `stop` — отписаться. Сама подписка — снаружи (`subscribe`), чтобы тесты обходились без `LinkClient`.
@MainActor
final class LinkFollower {
    private(set) var id: String?
    private var observer: AnyCancellable?
    private let subscribe: @MainActor (String) -> AnyCancellable

    init(subscribe: @escaping @MainActor (String) -> AnyCancellable) { self.subscribe = subscribe }

    /// true — подписались заново (ПК сменился или подписки не было).
    @discardableResult
    func follow(_ id: String) -> Bool {
        guard id != self.id || observer == nil else { return false }
        observer = nil
        self.id = id
        observer = subscribe(id)
        return true
    }

    func stop() {
        observer = nil
        id = nil
    }
}
