import AppKit
import SwiftUI
import MUCore
import MUDesign

/// ДБЖ ПК на Mac (MOON-7): состояние приходит от приложения (MU Link `status.power`), отсюда — уведомления (свои окна
/// Mac Utils, без звука) и окно «Пропал свет». Только показ: ПК при пропаже света выключает приложение ДБЖ (ViewPower)
/// по своим настройкам, Mac им не управляет.
@MainActor
package final class PCPowerService: ObservableObject {
    package static let shared = PCPowerService()

    @Published package private(set) var snapshot: UPSSnapshot?
    /// Последние данные ДБЖ — переживают обрыв связи и перезапуск приложения.
    @Published package private(set) var last: UPSLast?
    private var asleep = false
    /// Тикает раз в секунду, пока нет света: время без света в окне и в настройках.
    @Published package private(set) var now = Date()

    /// Уведомление: приложение показывает своим окном (по умолчанию — `Toast`).
    package var notify: (UPSNotice) -> Void = { notice in
        _ = Toast.show(notice.text, symbol: PCPowerService.symbol(for: notice), tint: PCPowerService.tint(for: notice))
    }

    /// ПК только что выключили, усыпили или перезагрузили с этого Mac (MU Link §6.8): обрыв связи — не «вероятно,
    /// выключился» от ДБЖ. Приложение отвечает недолго и только о первом ПК (`PCPowerTracker.quiet`).
    package var quietLinkDrop: () -> Bool = { false }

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
        last = UserDefaults.standard.data(forKey: Pref.pcPowerLast).flatMap { try? JSONDecoder().decode(UPSLast.self, from: $0) }
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PCPowerService.shared.willSleep() }
        })
        sleepObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PCPowerService.shared.didWake() }
        })
    }

    private func willSleep() {
        asleep = true
        // Обрыв считается с момента засыпания: ПК с меньшим `uptime` после пробуждения — перезапускался во сне Mac.
        notifier.linkLost(at: Date())
        freshness.sleep()
        stopTicker()
    }

    private func didWake() {
        asleep = false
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
            let quiet = quietLinkDrop()
            if quiet { Log.moonlight.info("ДБЖ: связь пропала после команды питания с Mac — без уведомления") }
            let drop = Self.linkDrop(&notifier, last: self.snapshot, quiet: quiet, at: now)
            if let notice = drop.notice {
                Log.moonlight.info("ДБЖ: уведомление «\(notice.title, privacy: .public)»")
                notify(notice)
            }
            // Выключение — только обрыв живой связи: после сна Mac неизвестно, когда ПК пропал.
            if drop.markOff, self.snapshot != nil, !asleep, var dropped = last, freshness.wokeAt.map({ dropped.at >= $0 }) ?? true {
                dropped.linkDropped(at: now)
                remember(dropped)
            }
            self.snapshot = nil
            stopTicker(); panel.close(); return
        }
        if old.map({ UPSPhase.of($0.reading) }) != UPSPhase.of(snapshot.reading) || old == nil {
            Log.moonlight.info("ДБЖ: \(UPSText.summary(snapshot, now: self.now) ?? "нет данных", privacy: .public), источник \(snapshot.reading.via?.rawValue ?? "?", privacy: .public)")
        }
        step()
    }

    /// Обрыв связи с ПК: что сказать и отмечать ли «ПК выключился в …» в последних данных. Был свежий кадр «на батарее» —
    /// один раз «вероятно, выключился». `quiet` — ПК выключают с этого Mac: ни того, ни другого (обрыв всё равно учтён).
    package static func linkDrop(_ notifier: inout UPSNotifier, last: UPSSnapshot?, quiet: Bool, at now: Date)
        -> (notice: UPSNotice?, markOff: Bool) {
        guard !quiet else { notifier.linkLost(at: now); return (nil, false) }
        return (notifier.linkDropped(last: last, at: now), true)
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
        if let seen = UPSLast(raw) { remember(seen) }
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

    private func remember(_ value: UPSLast?) {
        guard value != last else { return }
        last = value
        if let value, let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: Pref.pcPowerLast) }
        else { UserDefaults.standard.removeObject(forKey: Pref.pcPowerLast) }
    }

    /// Пару разорвали или связали другой ПК — прежние данные не о нём.
    package func forget() { remember(nil) }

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
    package func setForSnapshots(_ snapshot: UPSSnapshot?, now: Date, last: UPSLast? = nil) {
        self.last = last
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

    package nonisolated static func symbol(for notice: UPSNotice) -> String {
        switch notice {
        case .onBattery: return "bolt.slash.fill"
        case .pcOff: return "power"
        case .restored: return "bolt.fill"
        }
    }

    package nonisolated static func tint(for notice: UPSNotice) -> Color {
        switch notice {
        case .onBattery, .pcOff: return .orange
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
