import AppKit
import Combine
import SwiftUI
import MUCore
import MUDesign
import MUPCPower
import MUPCStatus
import MUPower

/// «Свет дома» в приложении: служба `MUPower`, подпись у значка ПК, свои окна уведомлений и ДБЖ рабочего ПК из
/// `MUPCPower` (модули друг от друга не зависят — поля переносятся здесь).
@MainActor
enum PowerGlue {
    /// Под тестами — без сети, файла с токеном и настроек этого Mac.
    static let service: PowerService = AppEnvironment.isRunningTests
        ? PowerService(transport: PowerOffline(), tokens: PowerNoToken(), defaults: UserDefaults(suiteName: "mac-utils.power-tests") ?? .standard)
        : PowerService()

    private static var observers: Set<AnyCancellable> = []
    private static var timer: Timer?

    static func start() {
        guard timer == nil else { return }
        service.notify = show
        service.onChange = { PCStatusCenter.lightChanged(extra(service)) }
        let link = LinkCenter.client
        Publishers.CombineLatest3(PCPowerService.shared.$snapshot, PCPowerService.shared.$last, link.$pair)
            .receive(on: RunLoop.main)
            .sink { snapshot, last, pair in MainActor.assumeIsolated { syncUPS(snapshot, last: last, pcName: pair?.displayName) } }
            .store(in: &observers)
        // Время идёт: «нет 47 мин», «через 30 мин», «нет данных» и смена настроек.
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            MainActor.assumeIsolated {
                syncUPS(PCPowerService.shared.snapshot, last: PCPowerService.shared.last, pcName: LinkCenter.client.pair?.displayName)
                service.tick()
            }
        }
        service.start()
        service.tick()
    }

    static func stop() {
        timer?.invalidate()
        timer = nil
        observers.removeAll()
        service.stop()
    }

    private static func syncUPS(_ snapshot: UPSSnapshot?, last: UPSLast?, pcName: String?) {
        let block = PowerPrefs.bool(PowerPrefs.upsBlock, default: true, in: service.defaults)
        let value = block ? ups(snapshot, last: last, linkedPC: pcName, now: Date()) : nil
        if value != service.ups { service.ups = value }
    }

    /// nil — блока нет: ПК не связан или он на связи и ДБЖ на нём не найден. Нет связи или старый кадр — что было
    /// последним (`last`).
    static func ups(_ snapshot: UPSSnapshot?, last: UPSLast? = nil, linkedPC: String?, now: Date,
                    calendar: Calendar = .autoupdatingCurrent) -> PowerUPS? {
        guard let linkedPC else { return nil }
        let name = linkedPC.isEmpty ? L("ПК") : linkedPC
        guard let s = snapshot, !s.isStale(now: now) else {
            return PowerUPS(name: name, onBattery: nil, note: UPSText.offline(last, now: now, calendar: calendar))
        }
        let phase = UPSPhase.of(s.reading)
        guard phase != .unknown else { return nil }
        let onBattery = phase.isOutage
        return PowerUPS(name: s.pcName, onBattery: onBattery, percent: s.reading.percent, minutesLeft: s.reading.minutesLeft,
                        // Только состояние: кто и когда выключит ПК, решает приложение ДБЖ на ПК (Mac Utils этого не знает и не делает).
                        onBatterySec: onBattery ? UPSText.onBattery(s, now: now) : nil, note: nil)
    }

    /// Что писать у значка ПК; nil — свет выключен или не настроен (значок живёт по правилам ПК).
    static func extra(_ service: PowerService) -> PCStatusItemExtra? {
        guard service.configured else { return nil }
        let phase = service.phase
        let title = service.text.title(phase, now: service.now)
        guard let label = service.barLabel else { return PCStatusItemExtra(text: nil, accessibility: title) }
        let tone: PCStatusItemExtra.Tone
        switch label.tone {
        case .plain: tone = .plain
        case .soon: tone = .warning
        case .off: tone = .alert
        case .unknown: tone = .muted
        }
        // Значок и цвет VoiceOver не прочтёт — сказать словами то, что написано у значка.
        let spoken: String
        switch label.tone {
        case .soon: spoken = L("%@, отключение %@", title, label.text)
        case .unknown: spoken = L("Свет: состояние неизвестно")
        case .off, .plain: spoken = title
        }
        return PCStatusItemExtra(text: label.text, tone: tone, accessibility: spoken)
    }

    private static func show(_ notice: PowerNotice) {
        let symbol: String, tint: Color
        switch notice.kind {
        case .lost: symbol = "bolt.slash.fill"; tint = .red
        case .back: symbol = "lightbulb.fill"; tint = .green
        case .soon: symbol = "clock.fill"; tint = .orange
        case .schedule: symbol = "calendar"; tint = .orange
        case .silent: symbol = "questionmark.circle.fill"; tint = .gray
        case .summary: symbol = "bolt.fill"; tint = .orange
        }
        Toast.show(notice.title, symbol: symbol, tint: tint, action: Toast.Action(title: L("Открыть")) { PCStatusCenter.showPanel() },
                   detail: notice.detail.isEmpty ? nil : notice.detail, duration: 8)
    }
}

private struct PowerOffline: PowerTransport {
    func get(_ path: String, endpoint: PowerEndpoint, token: String, headers: [String: String]) async throws -> PowerResponse {
        throw PowerHTTPError.closed
    }
    func events(endpoint: PowerEndpoint, token: String, lastID: String?) -> AsyncThrowingStream<PowerSSE.Event, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

private struct PowerNoToken: PowerTokenStore {
    func load() -> String? { nil }
    func save(_ token: String) throws {}
}
