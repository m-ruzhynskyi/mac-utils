import CoreMedia
import Foundation
import MUStreamCore

/// Один сеанс від адреси до картинки. Вікна не знає.
@MainActor
public final class StreamSession {
    public private(set) var machine = SessionMachine()
    public var state: SessionState { machine.state }
    public private(set) var hostName = ""
    public private(set) var settings = StreamSettings()

    public var onState: ((SessionState) -> Void)?
    public var onStats: ((StreamStats) -> Void)?
    /// Кадри йдуть із потоку декодера, повз головний потік.
    public var onFrame: (@Sendable (CMSampleBuffer) -> Void)?

    private let store: HostStore
    private var task: Task<Void, Never>?
    private var timer: Timer?
    private var ticks = 0
    /// Запізнілі події попереднього сеансу відкидаються.
    private var generation = 0
    private var stopping = false
    private var afterStop: [() -> Void] = []

    public init(store: HostStore) { self.store = store }

    public func start(host text: String, settings: StreamSettings) {
        // Попереднє з’єднання ще зупиняється — почати після нього.
        if stopping { afterStop.append { [weak self] in self?.start(host: text, settings: settings) }; return }
        guard apply(.start) else { return }
        generation += 1
        self.settings = settings.sanitized
        guard let address = HostAddress(text) else { return finish(.failed(.badAddress)) }
        StreamLog.shared.hide([address.host])
        StreamLog.shared.write("сеанс: \(self.settings.width)×\(self.settings.height)@\(self.settings.fps), \(self.settings.bitrateKbps) кбіт/с, "
            + "\(self.settings.codec.rawValue)\(self.settings.yuv444 ? " 4:4:4" : ""), \(address.isTailscale ? "Tailscale" : "пряма адреса")")
        let mine = generation
        task = Task { [weak self] in
            do { try await self?.run(address, generation: mine) } catch is CancellationError {} catch {
                guard let self, mine == self.generation else { return }
                finish(.failed(error as? StreamFailure ?? .unreachable(error.localizedDescription)))
            }
        }
    }

    private func run(_ address: HostAddress, generation mine: Int) async throws {
        let client = HostClient(address: address, identity: try store.identity())
        var known = store.host(address)
        var info = try await client.serverInfo(pinned: known?.certificate)
        hostName = info.name.isEmpty ? address.host : info.name
        StreamLog.shared.hide([info.name])
        if !info.paired {
            let pin = HostClient.makePIN()
            apply(.needsPairing(pin: pin))
            let certificate = try await client.pair(pin: pin, deviceName: "MU-Stream", httpsPort: info.httpsPort)
            try store.remember(address, certificate: certificate, name: hostName)
            known = store.host(address)
            apply(.paired)
            info = try await client.serverInfo(pinned: certificate)
        }
        guard let certificate = known?.certificate, info.paired else { throw StreamFailure.pairingRejected("ПК не підтвердив зв’язок") }
        guard StreamConnection.supports(settings.codec, server: info.codecModes) else { throw StreamFailure.codecUnsupported }
        guard let app = HostApp.find(settings.app, in: try await client.apps(info, pinned: certificate)) else {
            throw StreamFailure.appNotFound(settings.app.isEmpty ? "Desktop" : settings.app)
        }
        apply(.launching)
        let key = Self.random(16), iv = Self.random(4) + Data(count: 12)
        let rtsp = try await client.launch(app, info: info, settings: settings, key: key, iv: iv, pinned: certificate)
        try Task.checkCancellation()
        guard mine == generation, state == .launching else { return }
        let frame = onFrame
        StreamConnection.shared.start(host: address, info: info, rtsp: rtsp, settings: settings, key: key, iv: iv, onFrame: { frame?($0) }) { [weak self] event in
            Task { @MainActor in
                guard let self, mine == self.generation else { return }
                self.handle(event)
            }
        }
        connected = true
    }

    private var connected = false

    private static func random(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    private func handle(_ event: StreamConnection.Event) {
        switch event {
        case let .stage(name): apply(.stage(name))
        case .connected: apply(.connected)
        case .firstFrame:
            apply(.firstFrame)
            startStats()
        case let .ended(reason): finish(reason)
        }
    }

    private func startStats() {
        timer?.invalidate()
        ticks = 0
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let stats = StreamConnection.shared.snapshot() else { return }
                self.onStats?(stats)
                self.ticks += 1
                if self.ticks % 10 == 0 {
                    StreamLog.shared.write("\(stats.line) · декодер \(String(format: "%.1f", stats.decodeMs)) мс · \(String(format: "%.1f", stats.mbps)) Мбіт/с")
                }
            }
        }
    }

    /// Завершити сеанс. Програма на ПК лишається відкритою, як після виходу з Moonlight.
    public func stop(_ reason: EndReason = .user) { if state.isActive { finish(reason) } }

    private func finish(_ reason: EndReason) {
        timer?.invalidate()
        timer = nil
        task?.cancel()
        task = nil
        generation += 1
        if connected {
            connected = false
            stopping = true
            StreamConnection.shared.stop { [weak self] in Task { @MainActor in self?.stopped() } }
        }
        if case let .failed(failure) = reason { StreamLog.shared.write("завершено: \(failure.code) — \(failure.message)") } else { StreamLog.shared.write("завершено: \(reason)") }
        apply(.finish(reason))
    }

    private func stopped() {
        stopping = false
        let waiting = afterStop
        afterStop = []
        waiting.forEach { $0() }
    }

    /// Виконати, коли з’єднання повністю зупинено (вихід із програми).
    public func whenStopped(_ action: @escaping () -> Void) {
        if stopping { afterStop.append(action) } else { action() }
    }

    public func forget(host text: String) throws {
        if let address = HostAddress(text) { try store.forget(address) }
    }

    @discardableResult
    private func apply(_ event: SessionEvent) -> Bool {
        guard machine.apply(event) else { return false }
        if case .pairing = state { StreamLog.shared.write("стан: pairing") } else { StreamLog.shared.write("стан: \(state.name)") }
        onState?(state)
        return true
    }
}
