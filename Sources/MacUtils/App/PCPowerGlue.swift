import Combine
import Foundation
import MULink
import MUPCPower

/// ДБЖ ПК (MOON-7): MU Link → `PCPowerService`. Модуль `MUPCPower` от MU Link не зависит — поля переносятся здесь.
@MainActor
enum PCPowerGlue {
    private static var subscription: AnyCancellable?

    static func start(client: LinkClient = LinkCenter.client) {
        guard subscription == nil else { return }
        PCPowerService.shared.sendShutdown = { [weak client] in
            guard let client else { return LinkClient.CommandResult.notConnected.text }
            let result = await client.shutdown()
            return result == .done ? nil : result.text
        }
        // Время получения — на каждый `status` (пинг меняет `state` каждые 5 с, но не сбрасывает отсчёт).
        let status = client.$status.map { ($0, Date()) }
        subscription = Publishers.CombineLatest4(status, client.$state, client.$capabilities, client.$pair)
            .receive(on: DispatchQueue.main)
            .sink { status, state, caps, pair in
                MainActor.assumeIsolated {
                    PCPowerService.shared.update(snapshot(status: status.0, receivedAt: status.1, state: state, caps: caps,
                                                          pcName: pair?.displayName ?? ""))
                }
            }
    }

    /// nil — нет связи или ПК не связан: окна ДБЖ нет («ПК пропал» — забота «ПК в строке меню»).
    static func snapshot(status: LinkStatus?, receivedAt: Date, state: LinkClient.State, caps: [String], pcName: String) -> UPSSnapshot? {
        guard case .online = state, let status else { return nil }
        return UPSSnapshot(reading: reading(status.power), receivedAt: receivedAt, online: true,
                           canShutdown: caps.contains(LinkWire.Cap.shutdown), pcName: pcName.isEmpty ? status.name : pcName)
    }

    static func reading(_ p: LinkPower) -> UPSReading {
        UPSReading(source: UPSReading.Source(rawValue: p.source.rawValue) ?? .unknown, percent: p.percent, minutesLeft: p.minutesLeft,
                   via: p.via.flatMap { UPSReading.Via(rawValue: $0.rawValue) }, onBatterySec: p.onBatterySec, low: p.low,
                   shutdownBy: p.shutdownBy.flatMap { UPSReading.ShutdownBy(rawValue: $0.rawValue) },
                   shutdownInSec: p.shutdownInSec, shuttingDown: p.shuttingDown)
    }
}
