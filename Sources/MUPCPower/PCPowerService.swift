import AppKit
import SwiftUI
import MUCore
import MUDesign

/// ДБЖ ПК на Mac (MOON-7): состояние приходит от приложения (MU Link `status.power`), отсюда — уведомления (свои окна
/// Mac Utils, без звука), окно «Пропал свет» и «Выключить ПК сейчас» (только связанный ПК, с подтверждением, команда с ack).
@MainActor
package final class PCPowerService: ObservableObject {
    package static let shared = PCPowerService()

    @Published package private(set) var snapshot: UPSSnapshot?
    /// Тикает раз в секунду, пока нет света: отсчёт в окне и в настройках.
    @Published package private(set) var now = Date()
    /// Команда выключения в пути (кнопка неактивна).
    @Published package private(set) var sendingShutdown = false

    /// Выключить ПК: приложение отправляет `shutdown` по MU Link; nil — ПК принял (окно 60 с на ПК), строка — почему нет.
    package var sendShutdown: () async -> String? = { "Нет связи с ПК" }
    /// Уведомление: приложение показывает своим окном (по умолчанию — `Toast`).
    package var notify: (UPSNotice) -> Void = { notice in
        _ = Toast.show("\(notice.title). \(notice.detail)", symbol: PCPowerService.symbol(for: notice), tint: PCPowerService.tint(for: notice))
    }

    private var notifier = UPSNotifier()
    private var freshness = UPSFreshness()
    /// Последний кадр от приложения; на экран (`snapshot`) — только свежий.
    private var raw: UPSSnapshot?
    private var sleepObservers: [NSObjectProtocol] = []
    private var ticker: Timer?
    private let panel = PCPowerPanelController()
    /// Окно свернули в эту пропажу света — не открывать снова до следующей.
    private var panelDismissed = false

    private init() {
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PCPowerService.shared.willSleep() }
        })
        sleepObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PCPowerService.shared.didWake() }
        })
    }

    private func willSleep() {
        // Обрыв считается с момента засыпания: ПК с меньшим `uptime` после пробуждения — перезапускался во сне Mac.
        notifier.linkLost(at: Date())
        freshness.sleep()
        stopTicker()
    }

    private func didWake() {
        Log.moonlight.info("ДБЖ: Mac проснулся — жду свежий status ПК")
        freshness.wake(now: Date())
        notifier.linkLost(at: Date())
        now = Date()
        step()
    }

    package var panelEnabled: Bool { UserDefaults.standard.object(forKey: Pref.pcPowerPanel) as? Bool ?? true }

    /// Новое показание от ПК (или смена связи).
    package func update(_ snapshot: UPSSnapshot?) {
        let old = raw
        raw = snapshot
        now = Date()
        guard let snapshot else {
            // Связь пропала: окна нет, а при возвращении «выключение отменено» уже не верно (ПК мог выключиться).
            notifier.linkLost(at: Date())
            self.snapshot = nil
            stopTicker(); panel.close(); return
        }
        if old.map({ UPSPhase.of($0.reading) }) != UPSPhase.of(snapshot.reading) || old == nil {
            Log.moonlight.info("ДБЖ: \(UPSText.summary(snapshot, now: self.now) ?? "нет данных", privacy: .public), выключит \(snapshot.reading.shutdownBy?.rawValue ?? "?", privacy: .public), источник \(snapshot.reading.via?.rawValue ?? "?", privacy: .public)")
        }
        step()
    }

    private func step() {
        guard let raw else { return }
        guard freshness.usable(raw, now: now) else {
            // Старый кадр «пропал свет» (сон Mac, переподключение): ни окна, ни уведомлений, пока ПК не пришлёт новый.
            if snapshot != nil { Log.moonlight.info("ДБЖ: кадр ПК устарел — окно закрыто до свежего status") }
            snapshot = nil
            stopTicker(); panel.close()
            return
        }
        snapshot = raw
        let snapshot = raw
        for notice in notifier.step(snapshot, now: now) {
            Log.moonlight.info("ДБЖ: уведомление «\(notice.title, privacy: .public)»")
            notify(notice)
        }
        let outage = UPSPhase.of(snapshot.reading).isOutage
        if outage {
            startTicker()
            if panelEnabled, !panelDismissed { panel.show(service: self) }
        } else if UPSPhase.of(snapshot.reading) == .ac {
            stopTicker()
            panel.close()
            panelDismissed = false
        }
    }

    private func startTicker() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                let service = PCPowerService.shared
                service.now = Date()
                if let asleepAt = service.freshness.tick(now: service.now, uptime: ProcessInfo.processInfo.systemUptime) {
                    // Тёмное пробуждение без didWake: стенные часы ушли вперёд, а время работы Mac — нет.
                    Log.moonlight.info("ДБЖ: Mac спал (часы ушли вперёд) — жду свежий status ПК")
                    service.notifier.linkLost(at: asleepAt)
                }
                service.step()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
        freshness.sleep()
    }

    /// Снимки и тесты: состояние без уведомлений и окон.
    package func setForSnapshots(_ snapshot: UPSSnapshot?, now: Date) {
        self.raw = snapshot
        self.snapshot = snapshot
        self.now = now
    }

    /// «Свернуть в строку меню»: окно закрыто до следующей пропажи света.
    package func dismissPanel() {
        panelDismissed = true
        panel.close()
    }

    /// Настройка «Окно „Пропал свет“ на Mac» выключена — закрыть открытое.
    package func panelSettingChanged() {
        if !panelEnabled { panel.close() } else { step() }
    }

    /// Подтверждено в окне Mac Utils — отправить `shutdown`.
    package func confirmShutdown() {
        guard !sendingShutdown, let name = snapshot?.pcName else { return }
        sendingShutdown = true
        Log.moonlight.info("ДБЖ: «Выключить ПК сейчас» — команда отправляется")
        Task { @MainActor in
            let problem = await sendShutdown()
            sendingShutdown = false
            if let problem {
                Log.moonlight.error("ДБЖ: выключение не принято: \(problem, privacy: .public)")
                _ = Toast.show("\(name) не выключен: \(problem)", symbol: "exclamationmark.triangle.fill", tint: .orange)
            } else {
                Log.moonlight.info("ДБЖ: ПК принял выключение (окно 60 с на ПК)")
                _ = Toast.show("\(name) выключится через 60 с — отменить можно на ПК", symbol: "power", tint: .orange)
            }
        }
    }

    package nonisolated static func symbol(for notice: UPSNotice) -> String {
        switch notice {
        case .onBattery: return "bolt.slash.fill"
        case .shutdownSoon: return "power"
        case .restored: return "bolt.fill"
        }
    }

    package nonisolated static func tint(for notice: UPSNotice) -> Color {
        switch notice {
        case .onBattery, .shutdownSoon: return .orange
        case .restored: return .green
        }
    }
}

/// Окно «Пропал свет» — своё окно Mac Utils поверх всех Spaces (и поверх полноэкранного Moonlight), не активирует приложение.
@MainActor
final class PCPowerPanelController {
    private var panel: NSPanel?

    func show(service: PCPowerService) {
        if let panel { if !panel.isVisible { panel.orderFrontRegardlessOnScreen("ДБЖ: окно «Пропал свет»") }; return }
        let panel = HUDPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 320), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = FirstMouseHostingView(rootView: PowerOutageView(service: service))
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - panel.frame.width - 16, y: screen.maxY - 16))
        }
        panel.orderFrontRegardlessOnScreen("ДБЖ: окно «Пропал свет»")
        self.panel = panel
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}
