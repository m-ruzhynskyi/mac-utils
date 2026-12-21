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
    /// Останній момент, коли ввід ще дійде до ПК: тут відпускають натиснуті клавіші й кнопки миші.
    public var onWillStop: (() -> Void)?

    private let store: HostStore
    private let link: any StreamLink
    private var task: Task<Void, Never>?
    private var timer: Timer?
    private var ticks = 0
    /// Запізнілі події попереднього сеансу відкидаються.
    private var generation = 0
    /// Мітка поточного сеансу: змінюється з кожним `start`.
    public var generationToken: Int { generation }
    private var stopping = false
    private var afterStop: [() -> Void] = []

    private var pendingStart: (() -> Void)?
    /// Іде «Завершити сеанс на ПК»: нове підключення чекає, інакше запізнілий `/cancel` закрив би щойно запущене.
    private var quitting = 0
    /// Скільки чекати, доки ПК звільниться після `/cancel`. Тести вкорочують.
    public static var releaseTimeout: Double = 5

    /// На ПК ту саму програму відкрив хтось інший. Вікно питає людину й відповідає через `answerRestart`.
    public var onAskRestart: ((_ app: String) -> Void)?
    private var answer: (question: Int, done: CheckedContinuation<Bool, Never>)?
    private var questions = 0

    public convenience init(store: HostStore) { self.init(store: store, link: StreamConnection.shared) }

    init(store: HostStore, link: any StreamLink) {
        self.store = store
        self.link = link
    }

    /// Запуск відкладено до зупинки попереднього з’єднання або кінця «Завершити сеанс на ПК».
    public var isStartPending: Bool { pendingStart != nil }

    public func start(host text: String, settings: StreamSettings) {
        // Попереднє з’єднання ще зупиняється — почати після нього.
        if stopping || quitting > 0 { pendingStart = { [weak self] in self?.start(host: text, settings: settings) }; return }
        guard apply(.start) else { return }
        generation += 1
        self.settings = settings.sanitized
        guard let address = HostAddress(text) else { return finish(.failed(.badAddress)) }
        StreamLog.shared.hide([address.host])
        StreamLog.shared.write("сеанс: \(self.settings.width)×\(self.settings.height)@\(self.settings.fps), \(self.settings.bitrate()) кбіт/с\(self.settings.customBitrate ? "" : " (авто)"), "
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
        let wanted = LaunchedMode(appID: app.id, settings: settings)
        // Запам’ятоване стосується лише нашої програми, поки вона відкрита.
        if info.currentGame != app.id, known?.launched != nil { try? store.setLaunched(address, nil) }
        apply(.launching)
        var plan = LaunchPlan.choose(currentGame: info.currentGame, wanted: wanted, launched: info.currentGame == app.id ? known?.launched : nil)
        if plan == .ask {
            StreamLog.shared.write("на ПК «\(app.title)» відкрив інший клієнт: питаю, чи перезапустити")
            plan = try await askRestart(app.title) ? .restart : .resume
            guard mine == generation else { return }
        }
        if plan == .restart {
            // Інакше картинка лишилася б у старому режимі дисплея ПК (смуги, «квадрат»).
            StreamLog.shared.write("на ПК відкрито з \(known?.launched?.text ?? "чужими параметрами"), треба \(wanted.text): закриваю й запускаю знову")
            info = try await Self.quit(client, info, certificate)
            try? store.setLaunched(address, nil)
        }
        StreamLog.shared.write(plan == .resume ? "запуск: під’єднуюся до відкритого" : "запуск: \(wanted.text)")
        let key = Self.random(16), iv = Self.random(4) + Data(count: 12)
        let rtsp = try await client.launch(app, info: info, settings: settings, key: key, iv: iv, pinned: certificate, resume: plan == .resume)
        // Підключилися як є до чужого запуску — з яким режимом, не знаємо.
        try? store.setLaunched(address, plan == .resume && known?.launched == nil ? nil : wanted)
        try Task.checkCancellation()
        guard mine == generation, state == .launching else { return }
        let frame = onFrame
        link.start(host: address, info: info, rtsp: rtsp, settings: settings, key: key, iv: iv, onFrame: { frame?($0) }) { [weak self] event in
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
                guard let self, let stats = self.link.snapshot() else { return }
                self.onStats?(stats)
                self.ticks += 1
                if self.ticks % 10 == 0 {
                    StreamLog.shared.write("\(stats.line) · декодер \(String(format: "%.1f", stats.decodeMs)) мс · \(String(format: "%.1f", stats.mbps)) Мбіт/с")
                }
            }
        }
    }

    /// Питання у вікні; поки людина думає, сеанс стоїть на «запускаю». Скасування сеансу — відповідь «ні» й вихід.
    private func askRestart(_ app: String) async throws -> Bool {
        let restart = await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                questions += 1
                answer = (questions, done)
                if Task.isCancelled { answerRestart(false) } else { onAskRestart?(app) }
            }
        } onCancel: { [question = questions + 1] in
            // Лише своє питання: запізніле скасування не відповідає на наступне.
            Task { @MainActor [weak self] in self?.answer(false, question: question) }
        }
        try Task.checkCancellation()
        StreamLog.shared.write(restart ? "відповідь: перезапустити" : "відповідь: підключитися як є")
        return restart
    }

    /// Відповідь на `onAskRestart`. Повторна чи запізніла нічого не робить.
    public func answerRestart(_ restart: Bool) { answer(restart, question: nil) }

    private func answer(_ restart: Bool, question: Int?) {
        guard let waiting = answer, question == nil || question == waiting.question else { return }
        answer = nil
        waiting.done.resume(returning: restart)
    }

    /// `/cancel` і чекає, доки ПК справді звільниться (до `releaseTimeout`). Повертає свіжий стан ПК.
    private static func quit(_ client: HostClient, _ info: ServerInfo, _ certificate: String) async throws -> ServerInfo {
        let closed = try await client.cancel(info, pinned: certificate)
        if !closed { StreamLog.shared.write("ПК відповів, що програму не закрив") }
        var fresh = info
        for _ in 0..<max(1, Int(releaseTimeout / 0.25)) {
            // Один невдалий запит стану не зриває запуску: спробуємо ще.
            do {
                fresh = try await client.serverInfo(pinned: certificate)
                if fresh.currentGame == 0 { return fresh }
            } catch is CancellationError {
                throw CancellationError()
            } catch {}
            try await Task.sleep(for: .milliseconds(250))
        }
        StreamLog.shared.write("ПК не звільнився за \(Self.seconds) після /cancel")
        return fresh
    }

    /// «Завершити сеанс на ПК»: відключитися й закрити програму на ПК, щоб наступне підключення почалося з чистого режиму.
    /// `done(nil)` — ПК вільний; інакше — що сказати людині.
    /// `/cancel` — лише коли з’єднання вже зупинилося: інакше відпускання клавіш і кінець сеансу могли б не дійти до ПК.
    public func quitOnHost(_ text: String, done: (@MainActor (_ problem: String?) -> Void)? = nil) {
        stop()
        guard let address = HostAddress(text), let certificate = store.host(address)?.certificate else {
            done?("Цей ПК ще не зв’язано з MU Stream")
            return
        }
        quitting += 1
        whenStopped { [weak self] in Task { @MainActor in await self?.quit(address, certificate, done) } }
    }

    private func quit(_ address: HostAddress, _ certificate: String, _ done: (@MainActor (String?) -> Void)?) async {
        var problem: String?
        do {
            let client = HostClient(address: address, identity: try store.identity())
            var info = try await client.serverInfo(pinned: certificate)
            if info.currentGame != 0 { info = try await Self.quit(client, info, certificate) }
            // Що б не сталося, режим запуску вже невідомий.
            try? store.setLaunched(address, nil)
            if info.currentGame == 0 {
                StreamLog.shared.write("сеанс на ПК завершено")
            } else {
                problem = "ПК не закрив сеанс за \(Self.seconds). Спробуйте ще раз або закрийте його на ПК"
                StreamLog.shared.write("сеанс на ПК не завершено: ПК не звільнився за \(Self.seconds)")
            }
        } catch {
            problem = "Не вдалося зв’язатися з ПК"
            StreamLog.shared.write("сеанс на ПК не завершено: \(error)")
        }
        quitDone()
        done?(problem)
    }

    private static var seconds: String { "\(Int(releaseTimeout.rounded())) с" }

    private func quitDone() {
        quitting = max(0, quitting - 1)
        guard quitting == 0 else { return }
        let start = pendingStart
        pendingStart = nil
        start?()
    }

    /// Завершити сеанс. Програма на ПК лишається відкритою, як після виходу з Moonlight.
    public func stop(_ reason: EndReason = .user) {
        pendingStart = nil
        if state.isActive { finish(reason) }
    }

    /// Mac засинає: повертається, коли ПК отримав відпускання клавіш і кінець сеансу (або минув час). Інакше Mac заснув би раніше.
    public func stopBeforeSleep(wait seconds: Double = 3) {
        stop(.failed(.slept))
        if stopping { link.waitUntilStopped(seconds: seconds) }
    }

    private func finish(_ reason: EndReason) {
        timer?.invalidate()
        timer = nil
        task?.cancel()
        task = nil
        generation += 1
        if connected {
            // Порядок важливий: після `stop` бібліотека нового вводу вже не приймає.
            onWillStop?()
            connected = false
            stopping = true
            link.stop { [weak self] in Task { @MainActor in self?.stopped() } }
        }
        if case let .failed(failure) = reason { StreamLog.shared.write("завершено: \(failure.code) — \(failure.message)") } else { StreamLog.shared.write("завершено: \(reason)") }
        apply(.finish(reason))
    }

    private func stopped() {
        stopping = false
        let waiting = afterStop
        afterStop = []
        waiting.forEach { $0() }
        let start = pendingStart
        pendingStart = nil
        start?()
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
