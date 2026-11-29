import AppKit
import Combine
import MUCore
import MUDesign
import MULink
import MUPCStatus
import SwiftUI

/// ПК в строке меню (MOON-3) в приложении: монитор `MUPCStatus`, значок с точкой, вкладка «ПК» поповера, окна о ПК,
/// «Подключить в Moonlight». Сведения MU Link (на связи, пинг, аптайм, ДБЖ, имя ПК) — из `LinkCenter.client`.
@MainActor
enum PCStatusCenter {
    /// Под тестами настройки Moonlight не читаются: в снимках интерфейса не должно быть адреса ПК этого Mac.
    static let monitor = PCStatusMonitor(moonlight: AppEnvironment.isRunningTests ? { _ in nil } : MoonlightPrefs.system,
                                         log: { Log.pcStatus.info("\($0, privacy: .public)") })
    private static let item = PCStatusItem(monitor: monitor)
    private static var observers: Set<AnyCancellable> = []
    private static var wakeObserver: NSObjectProtocol?
    private static var sleepObserver: NSObjectProtocol?

    static let moonlightBundleID = "com.moonlight-stream.Moonlight"

    static var actions: PCStatusActions {
        PCStatusActions(connect: { connect($0) }, openSettings: {
            AppStatusItem.shared.closeTools()
            SettingsWindowController.shared.show(section: .pc)
        })
    }

    /// Запуск приложения: проверки (если адрес ПК известен — сразу, иначе ждём адреса), значок, окна.
    static func start() {
        let client = LinkCenter.client
        client.$state.combineLatest(client.$status, client.$pair)
            .receive(on: RunLoop.main)
            .sink { state, status, pair in
                MainActor.assumeIsolated { monitor.noteLink(snapshot(state: state, status: status, pair: pair)) }
            }
            .store(in: &observers)
        monitor.$target
            .receive(on: RunLoop.main)
            .sink { target in MainActor.assumeIsolated { if target != nil { addPanelTabOnce() } } }
            .store(in: &observers)
        monitor.onEvent = { event, target in show(event, target: target) }
        item.onClick = { button in
            if AppStatusItem.shared.isShowingTools(section: .pc) { AppStatusItem.shared.closeTools() }
            else { AppStatusItem.shared.showTools(section: .pc, from: button) }
        }
        // Сон: проверки на паузу; пробуждение — сначала проверка, время сна не считается тишиной ПК.
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { monitor.sleep() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { monitor.wake() }
        }
        monitor.start()
        item.start()
    }

    static func stop() {
        monitor.stop()
        item.stop()
        observers.removeAll()
        for observer in [wakeObserver, sleepObserver].compactMap({ $0 }) { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        wakeObserver = nil
        sleepObserver = nil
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
        case .ac: return "от сети"
        case .battery: return p.percent.map { "от батареи \($0) %" } ?? "от батареи"
        case .unknown: return nil
        }
    }

    // MARK: - Окна о ПК

    private static func show(_ event: PCEvent, target: PCTarget) {
        let autoConnect = PCStatusPrefs.bool(PCStatusPrefs.autoConnect, default: false)
        if case .back = event, autoConnect {
            Log.pcStatus.info("ПК вернулся — переподключаю Moonlight (настройка «Переподключать сам»)")
            connect(monitor.selectedPreset)
        }
        guard PCStatusPrefs.bool(PCStatusPrefs.notify, default: true) else { return }
        let notice = PCNotice.text(event, name: target.name, tailscaleKnown: monitor.lastProbe?.tailscale != nil || TailscaleCLI().isInstalled)
        let tint: Color = notice.tone == .success ? .green : .orange
        if notice.offersConnect, !autoConnect {
            Toast.show(notice.title, symbol: notice.symbol, tint: tint,
                       action: Toast.Action(title: "Подключить") { connect(monitor.selectedPreset) },
                       detail: notice.detail, secondary: Toast.Action(title: "Позже") {}, duration: 12)
        } else {
            Toast.show(autoConnect && notice.offersConnect ? "\(notice.title) — подключаю Moonlight" : notice.title,
                       symbol: notice.symbol, tint: tint, detail: notice.detail, duration: 8)
        }
    }

    // MARK: - Подключить в Moonlight

    /// Moonlight уже открыт — вывести вперёд; иначе `open -a Moonlight --args stream …` с пресетом.
    static func connect(_ preset: MoonlightPreset) {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: moonlightBundleID).first {
            Log.pcStatus.info("Moonlight уже открыт — вывожу вперёд")
            running.activate()
            return
        }
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: moonlightBundleID) != nil else {
            Toast.show("Moonlight не установлен", symbol: "exclamationmark.triangle.fill", tint: .orange,
                       detail: "Установите Moonlight и добавьте в него ПК", duration: 5)
            return
        }
        guard let arguments = monitor.connectArguments(preset) else {
            Toast.show("Адрес ПК не годится для Moonlight", symbol: "exclamationmark.triangle.fill", tint: .orange, duration: 5)
            return
        }
        Log.pcStatus.info("подключаю: \(MoonlightCommand.shellLine(arguments), privacy: .private)")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = arguments
        do { try process.run() } catch {
            Log.pcStatus.error("не запустить Moonlight: \(error.localizedDescription, privacy: .public)")
            Toast.show("Не удалось открыть Moonlight", symbol: "exclamationmark.triangle.fill", tint: .orange, duration: 5)
        }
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
