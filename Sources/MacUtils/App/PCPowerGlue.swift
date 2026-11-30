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
        // Кадр — только из текущего подключения (ревью #234): при уходе из `.online` он сбрасывается, а после `ready`
        // ждём свежий `status` — старый кадр «на батарее» со старым временем дал бы неверное время без света.
        // Время получения — на каждый `status` (пинг меняет `state` каждые 5 с, но не трогает кадр).
        var current: (LinkStatus, Date)?
        var lastState = client.state
        var pcKey = client.pair?.pcKey
        func push() {
            MainActor.assumeIsolated {
                PCPowerService.shared.update(snapshot(status: current?.0, receivedAt: current?.1 ?? Date(), state: client.state,
                                                      pcName: client.pair?.displayName ?? ""))
            }
        }
        let statusSink = client.$status.dropFirst().receive(on: DispatchQueue.main).sink { status in
            current = status.map { ($0, Date()) }
            push()
        }
        let otherSink = Publishers.CombineLatest3(client.$state, client.$capabilities, client.$pair).receive(on: DispatchQueue.main)
            .sink { state, _, pair in
                // Пара могла ещё не прочитаться при запуске — забываем только при смене известной.
                if pcKey != nil, pair?.pcKey != pcKey { MainActor.assumeIsolated { PCPowerService.shared.forget() } }
                pcKey = pair?.pcKey
                if !isOnline(state) || !isOnline(lastState) { current = nil }
                lastState = state
                push()
            }
        subscription = AnyCancellable { statusSink.cancel(); otherSink.cancel() }
    }

    private static func isOnline(_ state: LinkClient.State) -> Bool { if case .online = state { return true }; return false }

    /// nil — нет связи или ПК не связан: окна ДБЖ нет («ПК пропал» — забота «ПК в строке меню»). `caps` ПК здесь не нужны:
    /// ДБЖ — только показ; `shutdown` из caps старого Share игнорируется.
    static func snapshot(status: LinkStatus?, receivedAt: Date, state: LinkClient.State, pcName: String) -> UPSSnapshot? {
        guard case .online = state, let status else { return nil }
        return UPSSnapshot(reading: reading(status.power), receivedAt: receivedAt, online: true,
                           pcName: pcName.isEmpty ? status.name : pcName, uptime: status.uptime)
    }

    static func reading(_ p: LinkPower) -> UPSReading {
        UPSReading(source: UPSReading.Source(rawValue: p.source.rawValue) ?? .unknown, percent: p.percent, minutesLeft: p.minutesLeft,
                   via: p.via.flatMap { UPSReading.Via(rawValue: $0.rawValue) }, onBatterySec: p.onBatterySec, low: p.low)
    }
}
