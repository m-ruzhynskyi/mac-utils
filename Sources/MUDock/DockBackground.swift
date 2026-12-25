import AppKit
import MUCore

/// Когда программа последний раз была впереди: только её код и время, на этом Mac. Пока плитка «Фоновые» выключена, записи нет.
package struct DockUsage: Codable, Equatable, Sendable {
    /// Столько можно не смотреть (перезапуск Mac Utils), и наблюдение считается непрерывным.
    package static let gap: TimeInterval = 15 * 60
    private static let keep: TimeInterval = 90 * 24 * 3600

    /// С какого времени смотрим без перерыва.
    package private(set) var since: Date
    package private(set) var seen: Date
    package private(set) var last: [String: Date] = [:]

    package init(now: Date) { since = now; seen = now }

    /// Mac Utils запустился. Пока он не работал, программу могли открывать, а мы бы не узнали: наблюдение начинается заново.
    /// Выключенный Mac не в счёт: `boot` — когда он включился.
    package mutating func resume(now: Date, boot: Date) {
        if now.timeIntervalSince(max(seen, boot)) > Self.gap || seen > now { since = now }
        last = last.filter { $0.value <= now && now.timeIntervalSince($0.value) < Self.keep }
        seen = now
    }

    /// Смотрим и сейчас; `front` — программа впереди.
    package mutating func note(_ front: String?, now: Date) {
        // Часы перевели назад: прежним датам верить нельзя.
        if seen > now { self = DockUsage(now: now) }
        seen = now
        if let front { last[front] = now }
    }

    package mutating func forget(_ bundleID: String) { last[bundleID] = nil }
}

/// Запущенная программа без окон.
package struct DockIdleApp: Equatable, Sendable {
    package let app: DockApp
    /// Часть macOS: показываем, но закрыть не предлагаем.
    package let isSystem: Bool
    /// Процессор за последнюю минуту, % одного ядра; nil — ещё не измерен.
    package let cpu: Double?
    package let memory: UInt64?

    package init(app: DockApp, isSystem: Bool = false, cpu: Double? = 0, memory: UInt64? = nil) {
        self.app = app; self.isSystem = isSystem; self.cpu = cpu; self.memory = memory
    }
}

/// Строка списка «Фоновые программы».
package struct DockBackgroundRow: Equatable, Identifiable, Sendable {
    package enum Status: Equatable, Sendable {
        /// Попросили закрыться, ждём.
        case closing
        /// Не закрылась: возможно, спрашивает о несохранённом.
        case stuck
        /// Закрылась и запустилась снова.
        case returned
        /// Выбрано «Не предлагать».
        case kept
        case busy(Int)
        /// Сколько дней назад была впереди: 0 — сегодня, 1 — вчера.
        case opened(daysAgo: Int)
        /// За всё время наблюдения впереди не была.
        case unseen(days: Int)
    }

    package let app: DockApp
    package let status: Status
    package let isSuggested: Bool
    package let memory: UInt64?
    package var id: pid_t { app.pid }

    package init(app: DockApp, status: Status, isSuggested: Bool = false, memory: UInt64? = nil) {
        self.app = app; self.status = status; self.isSuggested = isSuggested; self.memory = memory
    }
}

/// Плитка на панели: значки и сколько программ давно не открывали.
package struct DockBackgroundTile: Equatable, Sendable {
    package static let icons = 4
    package let apps: [DockApp]
    package let suggested: Int
    package init(apps: [DockApp], suggested: Int = 0) { self.apps = Array(apps.prefix(Self.icons)); self.suggested = suggested }
}

/// Что в списке и что предложить закрыть. Без системы: проверяется тестами. Сам ничего не закрывает.
package enum DockBackgroundRules {
    package static let day: TimeInterval = 24 * 3600
    /// Больше — программа чем-то занята.
    package static let busy: Double = 2
    /// Открывшееся сразу после включения Mac запустил не человек.
    package static let login: TimeInterval = 10 * 60

    /// Программа ли это для списка. Без значка в системном Dock — только самостоятельные: службы macOS и помощники внутри
    /// других программ человеку не знакомы, и закрывать их незачем.
    package static func isListed(_ app: DockApp, policy: NSApplication.ActivationPolicy, path: String?, own: pid_t) -> Bool {
        guard app.pid != own, app.bundleID != DockSettings.finder, let path, path.hasSuffix(".app") else { return false }
        if policy == .regular { return true }
        return policy == .accessory && !isSystem(path) && !path.contains(".app/")
    }

    package static func isSystem(_ path: String) -> Bool { ["/System/", "/Library/Apple/", "/usr/"].contains(where: path.hasPrefix) }

    /// `suggestAfter` — через сколько дней предлагать; 0 — никогда.
    package static func rows(_ apps: [DockIdleApp], usage: DockUsage, now: Date, boot: Date, suggestAfter: Int, kept: Set<String>,
                             closing: [pid_t: DockBackgroundRow.Status] = [:], calendar: Calendar = .current) -> [DockBackgroundRow] {
        let watched = now.timeIntervalSince(usage.since), needed = Double(suggestAfter) * day
        let all = apps.map { idle -> (row: DockBackgroundRow, used: Date) in
            let used = lastUsed(idle.app, usage: usage, boot: boot), isBusy = (idle.cpu ?? 0) >= busy
            let isKept = idle.app.bundleID.map(kept.contains) ?? false
            func row(_ status: DockBackgroundRow.Status, _ isSuggested: Bool = false) -> (DockBackgroundRow, Date) {
                (DockBackgroundRow(app: idle.app, status: status, isSuggested: isSuggested, memory: idle.memory), used ?? .distantPast)
            }
            if let status = closing[idle.app.pid] { return row(status) }
            if isKept { return row(.kept) }
            if isBusy, let cpu = idle.cpu { return row(.busy(Int(cpu.rounded()))) }
            // Нагрузку ещё не измерили или кода программы нет — судить рано.
            let isSuggested = suggestAfter > 0 && watched >= needed && idle.cpu != nil && idle.app.bundleID != nil && !idle.isSystem
                && now.timeIntervalSince(used ?? usage.since) >= needed
            guard let used else { return row(.unseen(days: Int(watched / day)), isSuggested) }
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: used), to: calendar.startOfDay(for: now)).day ?? 0
            return row(.opened(daysAgo: max(0, days)), isSuggested)
        }
        func byName(_ a: DockApp, _ b: DockApp) -> Bool {
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.pid < b.pid : order == .orderedAscending
        }
        return all.sorted { a, b in
            if a.row.isSuggested != b.row.isSuggested { return a.row.isSuggested }
            return a.row.isSuggested && a.used != b.used ? a.used < b.used : byName(a.row.app, b.row.app)
        }.map(\.row)
    }

    /// Последний раз: была впереди или её запустили. Запуск вместе с Mac — не в счёт.
    static func lastUsed(_ app: DockApp, usage: DockUsage, boot: Date) -> Date? {
        let launched = app.launched.flatMap { $0.timeIntervalSince(boot) > login ? $0 : nil }
        return [app.bundleID.flatMap { usage.last[$0] }, launched].compactMap { $0 }.max()
    }
}

/// Обращения к системе за расходом программ. Подменяются в тестах.
@MainActor
package struct DockBackgroundAccess {
    package var path: (pid_t) -> String?
    /// Секунды процессора с запуска и память; nil — система не ответила.
    package var load: (pid_t) -> (cpu: TimeInterval, memory: UInt64)?
    package var boot: () -> Date
    package var now: () -> Date

    package init(path: @escaping (pid_t) -> String?, load: @escaping (pid_t) -> (cpu: TimeInterval, memory: UInt64)?, boot: @escaping () -> Date,
                 now: @escaping () -> Date = { Date() }) {
        self.path = path; self.load = load; self.boot = boot; self.now = now
    }

    package static let system = DockBackgroundAccess(
        path: { NSRunningApplication(processIdentifier: $0)?.bundleURL?.path },
        load: { pid in
            var usage = rusage_info_v4()
            let isOK = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) == 0 }
            }
            guard isOK else { return nil }
            var base = mach_timebase_info_data_t()
            mach_timebase_info(&base)
            let ticks = Double(usage.ri_user_time + usage.ri_system_time)
            return (ticks * Double(base.numer) / Double(base.denom) / 1e9, usage.ri_phys_footprint)
        },
        boot: {
            var time = timeval(), size = MemoryLayout<timeval>.size, name = [CTL_KERN, KERN_BOOTTIME]
            guard sysctl(&name, 2, &time, &size, nil, 0) == 0 else { return .distantPast }
            return Date(timeIntervalSince1970: TimeInterval(time.tv_sec))
        })
}

/// Список программ без окон: наблюдение, расход, закрытие по кнопке человека.
@MainActor
package final class DockBackground {
    package static let key = "dockUsage"
    /// Раз в сколько секунд пересматриваем список: сам по себе и пока он открыт.
    package static let pause: TimeInterval = 10
    package static let openPause: TimeInterval = 2
    /// За сколько секунд усредняем процессор.
    package static let sample: TimeInterval = 60
    /// Сколько ждём закрытия.
    package static let patience: TimeInterval = 10
    /// Запустилась в это время после закрытия — вернулась сама.
    package static let comeback: TimeInterval = 60

    private let access: DockBackgroundAccess
    private let control: DockAppControl
    private let defaults: UserDefaults
    private(set) var usage: DockUsage?
    package private(set) var rows: [DockBackgroundRow] = []
    private var savedAt: TimeInterval = 0
    private var scannedAt: TimeInterval = -1000
    private var paths: [pid_t: String] = [:]
    private var samples: [pid_t: (at: TimeInterval, cpu: TimeInterval, percent: Double?)] = [:]
    private var closing: [pid_t: (id: String?, at: TimeInterval)] = [:]
    private var closed: [String: TimeInterval] = [:]
    private var returned: Set<pid_t> = []

    package init(access: DockBackgroundAccess? = nil, control: DockAppControl? = nil, defaults: UserDefaults = .standard) {
        self.access = access ?? .system
        self.control = control ?? .system
        self.defaults = defaults
    }

    package var isOn: Bool { usage != nil }

    /// Начать или продолжить наблюдение по прежней записи.
    package func start() {
        guard usage == nil else { return }
        let now = access.now()
        var usage = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(DockUsage.self, from: $0) } ?? DockUsage(now: now)
        usage.resume(now: now, boot: access.boot())
        self.usage = usage
        save()
    }

    /// Dock остановлен: наблюдение прерывается, запись остаётся.
    package func stop() {
        guard usage != nil else { return }
        usage?.note(nil, now: access.now())
        save()
        reset()
    }

    /// Плитку выключили: о программах больше ничего не храним.
    package func erase() {
        reset()
        defaults.removeObject(forKey: Self.key)
    }

    private func reset() {
        usage = nil
        rows = []
        (paths, samples, closing, closed, returned) = ([:], [:], [:], [:], [])
        scannedAt = -1000
    }

    private func save() {
        guard let usage, let data = try? JSONEncoder().encode(usage) else { return }
        defaults.set(data, forKey: Self.key)
        savedAt = ProcessInfo.processInfo.systemUptime
    }

    /// Кто сейчас впереди. Дёшево: зовётся при каждом опросе окон.
    package func note(front: (pid: pid_t, bundleID: String?)?, uptime: TimeInterval) {
        guard usage != nil else { return }
        usage?.note(front?.bundleID, now: access.now())
        // Открыли сами: «не закрылась» и «вернулась» больше не новость.
        if let front, returned.contains(front.pid) || closing[front.pid].map({ uptime - $0.at >= Self.patience }) == true {
            returned.remove(front.pid)
            closing[front.pid] = nil
            scannedAt = -1000
        }
        if uptime - savedAt >= Self.sample { save() }
    }

    package func isDue(uptime: TimeInterval, isOpen: Bool) -> Bool {
        usage != nil && uptime - scannedAt >= (isOpen || !closing.isEmpty ? Self.openPause : Self.pause)
    }

    package func invalidate() { scannedAt = -1000 }

    /// Пересмотреть список. `withWindows` — программы, у которых где-нибудь есть окно; `skips` — кого не показывать.
    package func scan(_ list: [DockAppList.Entry], withWindows: Set<pid_t>, settings: DockSettings, own: pid_t, uptime: TimeInterval, skips: (String?) -> Bool) {
        guard let usage else { return }
        scannedAt = uptime
        let alive = Set(list.map(\.app.pid))
        paths = paths.filter { alive.contains($0.key) }
        samples = samples.filter { alive.contains($0.key) }
        returned.formIntersection(alive)
        for (pid, item) in closing where !alive.contains(pid) {
            closing[pid] = nil
            if let id = item.id { closed[id] = uptime }
        }
        closed = closed.filter { uptime - $0.value < Self.comeback }
        let idle = list.compactMap { entry -> DockIdleApp? in
            let app = entry.app
            // Ту, что просим закрыться, не теряем: её вопрос о несохранённом — тоже окно.
            guard !withWindows.contains(app.pid) || closing[app.pid] != nil, !settings.isHidden(app.bundleID), !skips(app.bundleID) else { return nil }
            let path = paths[app.pid] ?? access.path(app.pid)
            paths[app.pid] = path
            guard let path, DockBackgroundRules.isListed(app, policy: entry.policy, path: path, own: own) else { return nil }
            // Второй экземпляр той же программы — ещё не возвращение: прежний закрыт, этот запущен позже.
            if let id = app.bundleID, closed[id] != nil, let launched = app.launched, access.now().timeIntervalSince(launched) < Self.comeback {
                closed[id] = nil
                returned.insert(app.pid)
            }
            let load = access.load(app.pid)
            return DockIdleApp(app: app, isSystem: DockBackgroundRules.isSystem(path), cpu: load.flatMap { percent(app.pid, $0.cpu, uptime) }, memory: load?.memory)
        }
        var states: [pid_t: DockBackgroundRow.Status] = [:]
        for pid in returned { states[pid] = .returned }
        for (pid, item) in closing { states[pid] = uptime - item.at < Self.patience ? .closing : .stuck }
        rows = DockBackgroundRules.rows(idle, usage: usage, now: access.now(), boot: access.boot(), suggestAfter: settings.backgroundDays,
                                        kept: Set(settings.backgroundKept), closing: states)
    }

    /// Средняя нагрузка за последнюю полную минуту.
    private func percent(_ pid: pid_t, _ cpu: TimeInterval, _ uptime: TimeInterval) -> Double? {
        guard let old = samples[pid], cpu >= old.cpu else {
            samples[pid] = (uptime, cpu, nil)
            return nil
        }
        guard uptime - old.at >= Self.sample else { return old.percent }
        let percent = (cpu - old.cpu) / (uptime - old.at) * 100
        samples[pid] = (uptime, cpu, percent)
        return percent
    }

    /// Обычная просьба закрыться — только по кнопке. О несохранённом программа спросит сама.
    package func close(_ ids: [pid_t], uptime: TimeInterval) {
        for row in rows where ids.contains(row.id) && row.status != .closing {
            closing[row.id] = (row.app.bundleID, uptime)
            returned.remove(row.id)
            control.perform(.quit, DockItem(row.app))
        }
        scannedAt = -1000
    }

    /// Наблюдаем меньше срока: сколько дней прошло; nil — срок прошёл или предлагать не просили.
    package func watchedDays(of needed: Int) -> Int? {
        guard needed > 0, let usage else { return nil }
        let days = Int(access.now().timeIntervalSince(usage.since) / DockBackgroundRules.day)
        return days < needed ? max(0, days) : nil
    }

    package var tile: DockBackgroundTile { DockBackgroundTile(apps: rows.map(\.app), suggested: rows.filter(\.isSuggested).count) }
}
