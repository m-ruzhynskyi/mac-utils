import AppKit
import Foundation
import Network
import SwiftUI

/// Связь с power-bot: `/status` раз в 30 с и по событию `/events`, график и история раз в 10 минут (по `ETag`).
/// После сна и смены сети — сразу заново. Уведомления — через `notify` (приложение показывает своими окнами).
@MainActor
package final class PowerService: ObservableObject {
    package static let pollEvery: TimeInterval = 30
    package static let planEvery: TimeInterval = 600

    @Published package private(set) var reading: PowerReading?
    @Published package private(set) var schedule: PowerSchedule?
    @Published package private(set) var history: PowerHistory?
    @Published package private(set) var failure: PowerUnknown?
    @Published package private(set) var now: Date
    @Published package private(set) var configured = false
    /// ДБЖ рабочего ПК — приносит приложение; nil — блок не показывать.
    @Published package var ups: PowerUPS? { didSet { noteUPS() } }
    @Published package private(set) var upsLog = PowerUPSLog()

    package var notify: (PowerNotice) -> Void = { _ in }
    /// Что-то изменилось: значок в строке меню перерисовать.
    package var onChange: () -> Void = {}

    package let defaults: UserDefaults
    package let calendar: Calendar
    package var text: PowerText { PowerText(calendar: calendar) }
    private let transport: PowerTransport
    private let tokens: PowerTokenStore
    private let clock: () -> Date

    private var endpoint: PowerEndpoint?
    private var token: String?
    private var memory = PowerNoticeMemory()
    private var etags: [String: String] = [:]
    private var planAt: Date?
    private var pollTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var observers: [NSObjectProtocol] = []
    private var running = false

    package init(transport: PowerTransport = PowerNetworkTransport(), tokens: PowerTokenStore = PowerTokenFile.standard,
                 defaults: UserDefaults = .standard, calendar: Calendar = .autoupdatingCurrent, clock: @escaping () -> Date = Date.init) {
        self.transport = transport
        self.tokens = tokens
        self.defaults = defaults
        self.calendar = calendar
        self.clock = clock
        now = clock()
        memory = decode(PowerPrefs.memory) ?? PowerNoticeMemory()
        upsLog = decode(PowerPrefs.upsLog) ?? PowerUPSLog()
        reload()
    }

    package var enabled: Bool { PowerPrefs.bool(PowerPrefs.enabled, default: false, in: defaults) }
    package var addressText: String { defaults.string(forKey: PowerPrefs.address) ?? "" }
    package var hasToken: Bool { token != nil }

    package var phase: PowerPhase {
        PowerModel.phase(configured: configured, reading: reading, failure: failure, now: now)
    }

    package var barLabel: PowerBarLabel? {
        guard enabled else { return nil }
        let minutes = PowerPrefs.notices(in: defaults).soonMinutes
        return text.barLabel(phase, schedule: schedule, mode: PowerPrefs.barMode(in: defaults), soon: TimeInterval(minutes * 60), now: now)
    }

    /// Адрес и токен заново из настроек.
    private func reload() {
        endpoint = PowerEndpoint.parse(addressText)
        token = enabled ? tokens.load() : nil
        configured = enabled && endpoint != nil && token != nil
        // Сохранённый график — на случай, когда Pi недоступен.
        if configured, schedule == nil, let data = defaults.data(forKey: PowerPrefs.cachedSchedule) {
            schedule = try? PowerJSON.decoder().decode(PowerSchedule.self, from: data)
        }
    }

    // MARK: - Настройки

    package func setEnabled(_ on: Bool) {
        defaults.set(on, forKey: PowerPrefs.enabled)
        settingsChanged()
    }

    /// false — адрес не из Tailscale.
    @discardableResult
    package func setAddress(_ value: String) -> Bool {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.isEmpty || PowerEndpoint.parse(value) != nil else { return false }
        if value != addressText { forget() }
        defaults.set(value, forKey: PowerPrefs.address)
        settingsChanged()
        return true
    }

    package func setToken(_ value: String) throws {
        try tokens.save(value)
        failure = nil
        settingsChanged()
    }

    /// Другой Pi — прежние данные о нём не говорят.
    private func forget() {
        reading = nil; schedule = nil; history = nil; failure = nil; etags = [:]; planAt = nil
        memory = PowerNoticeMemory()
        store(memory, PowerPrefs.memory)
        defaults.removeObject(forKey: PowerPrefs.cachedSchedule)
    }

    package func settingsChanged() {
        reload()
        if running { restart() }
        changed()
    }

    // MARK: - Работа

    package func start() {
        guard !running else { return }
        running = true
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pause() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restart() }
            },
        ]
        let monitor = NWPathMonitor()
        var seen: [String]?
        monitor.pathUpdateHandler = { [weak self] path in
            let now = path.availableInterfaces.map(\.name) + [path.status == .satisfied ? "+" : "-"]
            Task { @MainActor in
                if let before = seen, before != now { self?.restart() }
                seen = now
            }
        }
        monitor.start(queue: .global(qos: .utility))
        pathMonitor = monitor
        restart()
    }

    package func stop() {
        running = false
        pause()
        pathMonitor?.cancel()
        pathMonitor = nil
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
    }

    private func pause() {
        pollTask?.cancel(); pollTask = nil
        streamTask?.cancel(); streamTask = nil
    }

    private func restart() {
        pause()
        now = clock()
        guard running, configured else { changed(); return }
        planAt = nil
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: UInt64(Self.pollEvery * 1_000_000_000))
            }
        }
        streamTask = Task { [weak self] in
            var pause: UInt64 = 5
            var last: String?
            while !Task.isCancelled {
                guard let self, let endpoint = self.endpoint, let token = self.token else { return }
                do {
                    for try await event in self.transport.events(endpoint: endpoint, token: token, lastID: last) {
                        last = event.id ?? last
                        pause = 5
                        if event.type == "schedule" { self.planAt = nil }
                        if event.type == "power" { self.planAt = nil }
                        await self.refresh()
                    }
                } catch {}
                try? await Task.sleep(nanoseconds: pause * 1_000_000_000)
                pause = min(pause * 2, 60)
            }
        }
    }

    /// Один опрос: состояние, а раз в 10 минут — график и история.
    package func refresh() async {
        guard configured, let endpoint, let token else { changed(); return }
        do {
            let response = try await transport.get("/v1/status", endpoint: endpoint, token: token, headers: [:])
            guard current(endpoint, token) else { return }
            switch response.status {
            case 200:
                let status = try PowerJSON.decoder().decode(PowerStatus.self, from: response.body)
                reading = PowerReading(status: status, receivedAt: clock())
                failure = nil
            case 401: failure = .unauthorized
            case 503: failure = .starting; reading = nil
            default: failure = .piSilent
            }
            if response.status == 200, planAt.map({ clock().timeIntervalSince($0) >= Self.planEvery }) ?? true {
                let plan: PowerSchedule? = try await fetch("/v1/schedule", endpoint, token)
                let past: PowerHistory? = try await fetch("/v1/history?days=8", endpoint, token)
                guard current(endpoint, token) else { return }
                if let plan { schedule = plan }
                if let past { history = past }
                planAt = clock()
            }
        } catch {
            guard current(endpoint, token), !Task.isCancelled else { return }
            failure = .piSilent
        }
        changed()
    }

    /// Ответ на прежние настройки не годится.
    private func current(_ endpoint: PowerEndpoint, _ token: String) -> Bool { self.endpoint == endpoint && self.token == token }

    /// nil — не изменилось или данных у бота нет.
    private func fetch<T: Decodable>(_ path: String, _ endpoint: PowerEndpoint, _ token: String) async throws -> T? {
        let have = path.hasPrefix("/v1/schedule") ? schedule != nil && etags[path] != nil : history != nil
        let headers = have ? etags[path].map { ["If-None-Match": $0] } ?? [:] : [:]
        let response = try await transport.get(path, endpoint: endpoint, token: token, headers: headers)
        guard response.status == 200 else { return nil }
        let value = try PowerJSON.decoder().decode(T.self, from: response.body)
        etags[path] = response.headers["etag"]
        if path.hasPrefix("/v1/schedule") { defaults.set(response.body, forKey: PowerPrefs.cachedSchedule) }
        return value
    }

    /// «Проверить» в настройках.
    package func check() async -> String {
        guard let endpoint else { return L("Задайте адрес Pi") }
        guard let token = tokens.load() else { return L("Задайте токен") }
        let started = Date()
        do {
            let response = try await transport.get("/v1/status", endpoint: endpoint, token: token, headers: [:])
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            switch response.status {
            case 200:
                let status = try PowerJSON.decoder().decode(PowerStatus.self, from: response.body)
                let ago = status.lastCheckAt.map { " · " + L("бот проверял свет %lld с назад", max(0, Int(status.now.timeIntervalSince($0)))) } ?? ""
                return L("Связь есть · ответ %lld мс", ms) + ago
            case 401: return L("Токен не подошёл")
            case 503: return L("Бот только запустился — повторите через минуту")
            default: return L("Pi ответил ошибкой %@", "\(response.status)")
            }
        } catch {
            return L("Нет связи с Pi: проверьте Tailscale и адрес")
        }
    }

    /// Раз в несколько секунд: время идёт, предупреждения и «нет данных» наступают сами.
    package func tick() {
        now = clock()
        changed()
    }

    private func changed() {
        now = clock()
        if configured {
            let before = memory
            let notices = PowerNotifier(text: text).step(&memory, phase: phase, schedule: schedule, history: history,
                                                         settings: PowerPrefs.notices(in: defaults), now: now)
            // `seenAt` меняется каждый шаг — на диск раз в минуту или вместе с остальным.
            var comparable = memory
            comparable.seenAt = before.seenAt
            if comparable != before || memory.seenAt.map({ $0.timeIntervalSince(before.seenAt ?? .distantPast) > 60 }) ?? false {
                store(memory, PowerPrefs.memory)
            } else {
                memory.seenAt = before.seenAt
            }
            notices.forEach(notify)
        }
        onChange()
    }

    private func noteUPS() {
        var log = upsLog
        log.note(onBattery: ups?.onBattery, at: clock())
        if log != upsLog { upsLog = log; store(log, PowerPrefs.upsLog) }
    }

    private func decode<T: Decodable>(_ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private func store<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    /// Готовые данные без сети — для снимков интерфейса и тестов видов.
    package func show(reading: PowerReading?, schedule: PowerSchedule?, history: PowerHistory?, failure: PowerUnknown? = nil, configured: Bool = true) {
        self.reading = reading; self.schedule = schedule; self.history = history; self.failure = failure; self.configured = configured
        now = clock()
    }
}
