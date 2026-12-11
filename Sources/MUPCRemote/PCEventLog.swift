import Foundation

/// «Уведомления ПК» (этап ④): события из смены `status` — без нового сообщения протокола, поэтому работают и с уже
/// выпущенным приложением ПК. Mac сравнивает новый `status` с прошлым: версия приложения выросла — «обновление
/// поставлено»; ДБЖ: от сети → от батареи и обратно; RDP: активен → отключён. Первый `status` после запуска — только
/// запоминается (не «событие»), кроме версии: прошлая хранится между запусками (`versions`).
package struct PCEventLog: Sendable {
    /// Что Mac помнит о ПК между `status`.
    package struct Snapshot: Equatable, Sendable {
        package var app: String
        package var version: String
        package var onBattery: Bool?
        package var batteryPercent: Int?
        package var rdpActive: Bool?
        /// Сеанс RDP — с этого Mac: его закрыли здесь же, событие не нужно (ревью этапа ④).
        package var rdpFromThisMac: Bool
        package init(app: String, version: String, onBattery: Bool? = nil, batteryPercent: Int? = nil, rdpActive: Bool? = nil,
                     rdpFromThisMac: Bool = false) {
            self.app = app; self.version = version; self.onBattery = onBattery; self.batteryPercent = batteryPercent; self.rdpActive = rdpActive
            self.rdpFromThisMac = rdpFromThisMac
        }
    }

    package static let keep: TimeInterval = 24 * 3600
    package static let maxShown = 3
    package static let keepMax = 10

    private var last: [String: Snapshot] = [:]
    private var events: [String: [PCRemoteInfo.Event]] = [:]

    package init() {}

    /// Новый `status` ПК `id`; `knownVersion` — версия, которую Mac видел до запуска (nil — не знает).
    /// Возвращает новые события (для тоста).
    @discardableResult
    package mutating func observe(_ id: String, _ now: Snapshot, knownVersion: String?, at: Date = Date()) -> [PCRemoteInfo.Event] {
        let before = last[id]
        last[id] = now
        var new: [PCRemoteInfo.Event] = []
        let previousVersion = before?.version ?? knownVersion
        if let previousVersion, !previousVersion.isEmpty, !now.version.isEmpty, previousVersion != now.version,
           Self.isNewer(now.version, than: previousVersion) {
            new.append(.init(.updated(app: now.app, version: now.version), at: at))
        }
        if let before {
            if before.onBattery == false, now.onBattery == true { new.append(.init(.onBattery(percent: now.batteryPercent), at: at)) }
            if before.onBattery == true, now.onBattery == false { new.append(.init(.backOnAC, at: at)) }
            if before.rdpActive == true, now.rdpActive == false, !before.rdpFromThisMac { new.append(.init(.rdpDisconnected, at: at)) }
        }
        if !new.isEmpty {
            // Хранится только то, что ещё можно показать: за сутки и не больше `keepMax`.
            let list = (new.reversed() + (events[id] ?? [])).filter { at.timeIntervalSince($0.at) < Self.keep }
            events[id] = Array(list.prefix(Self.keepMax))
        }
        return new
    }

    /// До трёх событий за сутки, новые сверху.
    package func recent(_ id: String, now: Date = Date()) -> [PCRemoteInfo.Event] {
        Array((events[id] ?? []).filter { now.timeIntervalSince($0.at) < Self.keep }.prefix(Self.maxShown))
    }

    /// Сколько событий хранится (для теста: не растёт).
    package func storedCount(_ id: String) -> Int { events[id]?.count ?? 0 }

    package mutating func forget(_ id: String) { last[id] = nil; events[id] = nil }

    /// «1.5.0» новее «1.4.98»: по числам через точку; нечисловые части — как 0.
    package static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}
