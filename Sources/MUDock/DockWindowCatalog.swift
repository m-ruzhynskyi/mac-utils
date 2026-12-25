import AppKit
import ApplicationServices
import MUCore

/// Что Accessibility знает об окне программы.
package struct DockWindowFact: Equatable, Sendable {
    package let id: CGWindowID
    package let title: String
    package let frame: CGRect
    package let isMinimized: Bool
    /// Обычное окно, а не служебное (`AXWindowInfo.isStandard`).
    package let isOrdinary: Bool

    package init(id: CGWindowID, title: String, frame: CGRect, isMinimized: Bool, isOrdinary: Bool) {
        self.id = id; self.title = title; self.frame = frame; self.isMinimized = isMinimized; self.isOrdinary = isOrdinary
    }
}

/// Память об окнах одной программы. Без системы: проверяется тестами.
package struct DockAppMemory: Equatable {
    /// Второй раз Accessibility окна не знает — служебное. С первого раза не судим: новое окно попадает туда чуть позже,
    /// чем в список WindowServer.
    package static let missesForService = 2
    package static let maxPause: TimeInterval = 15

    package private(set) var facts: [CGWindowID: DockWindowFact] = [:]
    /// Окна, которые хоть раз были обычными: в другом Space Accessibility их не отдаёт, но служебными они не стали.
    private var ordinary: Set<CGWindowID> = []
    private var misses: [CGWindowID: Int] = [:]
    private var seen: Set<CGWindowID>?
    private var lastRead: TimeInterval = 0
    private var pause: TimeInterval = 1

    package init() {}

    /// Пора ли перечитать окна программы: их набор изменился, про какое-то ещё ничего не известно или есть свёрнутые
    /// (о закрытии свёрнутого никто не сообщит). Без причины программу не опрашиваем.
    package func needsRead(visible: Set<CGWindowID>, now: TimeInterval) -> Bool {
        guard let seen, seen == visible else { return true }
        let undecided = visible.contains { facts[$0] == nil && !ordinary.contains($0) }
        guard undecided || facts.values.contains(where: { !visible.contains($0.id) }) else { return false }
        return now - lastRead >= pause
    }

    /// `facts` nil — программа не ответила: прежнее остаётся.
    package mutating func update(_ facts: [DockWindowFact]?, visible: Set<CGWindowID>, now: TimeInterval) {
        pause = seen == visible ? min(pause * 2, Self.maxPause) : 1
        seen = visible
        lastRead = now
        guard let facts else { return }
        self.facts = Dictionary(facts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for fact in facts where fact.isOrdinary { ordinary.insert(fact.id); misses[fact.id] = nil }
        for id in visible where self.facts[id] == nil { misses[id, default: 0] += 1 }
        misses = misses.filter { visible.contains($0.key) }
    }

    package func isService(_ id: CGWindowID) -> Bool {
        if let fact = facts[id] { return !fact.isOrdinary }
        return !ordinary.contains(id) && (misses[id] ?? 0) >= Self.missesForService
    }

    /// Accessibility подтвердила: окно обычное. Для программ без значка в системном Dock сомнение — не в пользу окна.
    package func isKnownOrdinary(_ id: CGWindowID) -> Bool { facts[id]?.isOrdinary ?? ordinary.contains(id) }

    /// Свёрнутые окна, а у скрытой программы — все обычные.
    package func away(appHidden: Bool, visible: Set<CGWindowID>) -> [DockWindowFact] {
        facts.values.filter { $0.isOrdinary && ($0.isMinimized || appHidden) && !visible.contains($0.id) }.sorted { $0.id < $1.id }
    }
}

/// Окна по данным Accessibility: заголовки, служебные, свёрнутые. Читает в фоне по одной программе; зависшая задерживает
/// только чтение, панель работает по списку WindowServer (S3).
@MainActor
final class DockWindowCatalog {
    private var memory: [pid_t: DockAppMemory] = [:]
    private var reading: Set<pid_t> = []
    /// Сколько раз забывали: ответ, начатый до этого, уже не нужен.
    private var generation = 0
    let spaces = DockSpaces()
    private typealias Elsewhere = (seen: Set<CGWindowID>, at: TimeInterval, windows: [DockWindow])
    private var elsewhere: Elsewhere = ([], -1000, [])
    /// Своя у виджетов: программы и окна у них другие, общая память сбивала бы панель.
    private var widgetElsewhere: Elsewhere = ([], -1000, [])
    private var single: Elsewhere = ([], -1000, [])
    var changed: () -> Void = {}

    /// Обычные окна из `visible`, свёрнутые и, если `allSpaces`, окна невидимых сейчас Space.
    /// `background` — программы без значка в системном Dock: их окна — только подтверждённые.
    func windows(visible: [CGWindowEntry], apps: [pid_t: Bool], background: Set<pid_t> = [], allSpaces: Bool) -> [DockWindow] {
        let others = allSpaces ? elsewhere(visible: Set(visible.map(\.id)), apps: apps, cache: \.elsewhere) : []
        guard Permissions.accessibility else {
            memory = [:]
            return visible.filter { !background.contains($0.pid) }.map(DockWindow.init) + others
        }
        memory = memory.filter { apps[$0.key] != nil }
        let byApp = Dictionary(grouping: visible.filter { apps[$0.pid] != nil }, by: \.pid)
        let now = ProcessInfo.processInfo.systemUptime
        for pid in apps.keys where !reading.contains(pid) {
            let entries = byApp[pid] ?? []
            if (memory[pid] ?? DockAppMemory()).needsRead(visible: Set(entries.map(\.id)), now: now) {
                Task { await read(pid, entries) }
                reading.insert(pid)
            }
        }
        spaces.remember(visible.map(\.id))
        let shown = visible.filter {
            background.contains($0.pid) ? memory[$0.pid]?.isKnownOrdinary($0.id) == true : memory[$0.pid]?.isService($0.id) != true
        }.map(DockWindow.init)
        let ids = Set(visible.map(\.id))
        let away = memory.sorted { $0.key < $1.key }.flatMap { pid, memory in
            memory.away(appHidden: apps[pid] ?? false, visible: ids)
                .filter { allSpaces || spaces.isVisible($0.id) }
                .map { DockWindow(id: $0.id, pid: pid, frame: $0.frame, isAway: true) }
        }
        let awayIDs = Set(away.map(\.id))
        return shown + others.filter { !awayIDs.contains($0.id) && memory[$0.pid]?.isService($0.id) != true } + away
    }

    /// Есть ли у программы свёрнутые или скрытые обычные окна: без значка в системном Dock она держится на панели только ими.
    func hasAway(_ pid: pid_t, isHidden: Bool) -> Bool { memory[pid]?.away(appHidden: isHidden, visible: []).isEmpty == false }

    /// Программы, у которых где-нибудь есть окно: на экране, в другом Space, свёрнутое или скрытое. Сомнение — в пользу окна:
    /// по этому списку предлагают закрыть остальных. Перебирает все записи системы — звать редко.
    func withWindows(_ list: [DockAppList.Entry]) -> Set<pid_t> {
        let visible = CGWindowEntry.onScreen(), ids = Set(visible.map(\.id))
        var found = Set(visible.filter { memory[$0.pid]?.isService($0.id) != true }.map(\.pid))
        for entry in CGWindowEntry.all() where !ids.contains(entry.id) && !found.contains(entry.pid) && memory[entry.pid]?.isService(entry.id) != true {
            // Без Space — служебная запись или давно закрытое окно.
            if !DockSpaces.isAvailable || spaces.spaces(of: entry.id) != nil { found.insert(entry.pid) }
        }
        for app in list where !found.contains(app.app.pid) {
            // Скрытая программа, о которой Accessibility ещё ничего не сказала, может прятать окна.
            if hasAway(app.app.pid, isHidden: app.isHidden) || app.isHidden && memory[app.app.pid] == nil { found.insert(app.app.pid) }
        }
        return found
    }

    /// Окна программы в невидимых сейчас Space.
    func elsewhere(of pid: pid_t) -> [DockWindow] {
        // Список только одной программы: в общую память нельзя, панель потеряла бы окна остальных.
        single = ([], -1000, [])
        return elsewhere(visible: Set(CGWindowEntry.onScreen().map(\.id)), apps: [pid: false], cache: \.single)
    }

    /// Полный список WindowServer полон служебных записей: окном считается то, чей Space известен и сейчас не виден.
    /// Перебирать его дорого, поэтому — при смене видимых окон и раз в 2 с.
    private func elsewhere(visible: Set<CGWindowID>, apps: [pid_t: Bool], cache: ReferenceWritableKeyPath<DockWindowCatalog, Elsewhere>) -> [DockWindow] {
        let now = ProcessInfo.processInfo.systemUptime
        if self[keyPath: cache].seen != visible || now - self[keyPath: cache].at > 2 {
            let current = Set(spaces.layout().map(\.currentID))
            let list = current.isEmpty ? [] : CGWindowEntry.all().filter { !visible.contains($0.id) && apps[$0.pid] == false }
            self[keyPath: cache] = (visible, now, list.filter { spaces.spaces(of: $0.id).map { $0.isDisjoint(with: current) } ?? false }
                .map { DockWindow(id: $0.id, pid: $0.pid, frame: $0.frame, isElsewhere: true) })
        }
        return self[keyPath: cache].windows.filter { apps[$0.pid] == false }
    }

    /// Окна всех Space и свёрнутые для виджетов. Память не меняет и программы не опрашивает.
    func everywhere(visible: [CGWindowEntry], apps: [pid_t: Bool]) -> [DockWindow] {
        let ids = Set(visible.map(\.id))
        let away = memory.filter { apps[$0.key] != nil }.sorted { $0.key < $1.key }.flatMap { pid, memory in
            memory.away(appHidden: apps[pid] ?? false, visible: ids).map { DockWindow(id: $0.id, pid: pid, frame: $0.frame, isAway: true) }
        }
        let awayIDs = Set(away.map(\.id))
        let shown = visible.filter { apps[$0.pid] != nil }.map(DockWindow.init)
        let others = elsewhere(visible: ids, apps: apps, cache: \.widgetElsewhere).filter { !awayIDs.contains($0.id) }
        return (shown + others).filter { memory[$0.pid]?.isService($0.id) != true } + away
    }

    /// Dock выключили: заголовки чужих окон не держим.
    func forget() {
        generation += 1
        memory = [:]
        elsewhere = ([], -1000, [])
        widgetElsewhere = ([], -1000, [])
    }

    func title(_ id: CGWindowID, pid: pid_t) -> String { memory[pid]?.facts[id]?.title ?? "" }

    /// Свежие заголовки к открытию выбора.
    func reread(_ pid: pid_t) {
        guard Permissions.accessibility, reading.insert(pid).inserted else { return }
        let entries = CGWindowEntry.onScreen().filter { $0.pid == pid }
        Task { await read(pid, entries) }
    }

    private func read(_ pid: pid_t, _ entries: [CGWindowEntry]) async {
        let started = generation
        let facts = await DockAX.run { DockAX.facts(pid: pid, visible: entries) }
        reading.remove(pid)
        // Экран заблокировали, пока читали: ответу верить нельзя.
        guard started == generation, !DockController.isLocked else { return }
        let old = memory[pid]
        memory[pid, default: DockAppMemory()].update(facts, visible: Set(entries.map(\.id)), now: ProcessInfo.processInfo.systemUptime)
        if memory[pid] != old { changed() }
    }
}

/// Обращения к чужим программам через Accessibility: только на своей очереди, по одному.
enum DockAX {
    private static let queue = DispatchQueue(label: "mu.dock.ax", qos: .userInitiated)

    static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in queue.async { done.resume(returning: work()) } }
    }

    static func facts(pid: pid_t, visible: [CGWindowEntry]) -> [DockWindowFact]? {
        AXWindowInfo.windows(pid: pid)?.compactMap { window in
            // Номер окна даёт закрытая функция; без неё — единственное окно с той же рамкой.
            guard let id = window.windowID ?? DockWindowMatch.only(window.frame, in: visible) else { return nil }
            return DockWindowFact(id: id, title: window.title, frame: window.frame, isMinimized: window.isMinimized,
                                  isOrdinary: window.isStandard)
        }
    }
}

/// Поиск нужного окна (A8). По заголовку не ищем: у окон на разных экранах он бывает одинаковым.
package enum DockWindowMatch {
    package static func only(_ frame: CGRect, in entries: [CGWindowEntry]) -> CGWindowID? {
        let same = entries.filter { $0.frame == frame }
        return same.count == 1 ? same[0].id : nil
    }

    /// Место окна `id` в списке Accessibility: по номеру; если номеров там нет — по рамке, когда она одна такая.
    package static func index(of id: CGWindowID, frame: CGRect?, in windows: [(id: CGWindowID?, frame: CGRect)]) -> Int? {
        if let exact = windows.firstIndex(where: { $0.id == id }) { return exact }
        let same = windows.indices.filter { windows[$0].id == nil && windows[$0].frame == frame }
        return same.count == 1 ? same[0] : nil
    }
}

/// В каком Space окно. Закрытые функции только читают; нет их или ответа — свёрнутые окна не показываются (S2).
@MainActor
final class DockSpaces {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Displays = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias Spaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    private static let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static func function<T>(_ name: String, _: T.Type) -> T? {
        guard let library, let symbol = dlsym(library, name) else { return nil }
        return unsafeBitCast(symbol, to: T.self)
    }
    private static let connection = function("CGSMainConnectionID", Connection.self)
    private static let displays = function("CGSCopyManagedDisplaySpaces", Displays.self)
    private static let spaces = function("CGSCopySpacesForWindows", Spaces.self)

    private var last: Set<CGWindowID> = []
    private var known: [CGWindowID: Set<UInt64>] = [:]

    /// Space окна, пока оно на экране: у свёрнутого система может его уже не назвать.
    func remember(_ ids: [CGWindowID]) {
        let ids = Set(ids)
        guard ids != last else { return }
        last = ids
        for id in ids { if let found = Self.of(id) { known[id] = found } }
        if known.count > 500 { known = known.filter { ids.contains($0.key) } }
    }

    func isVisible(_ id: CGWindowID) -> Bool {
        guard let own = Self.of(id) ?? known[id] else { return false }
        return !own.isDisjoint(with: Set(layout().map(\.currentID)))
    }

    func spaces(of id: CGWindowID) -> Set<UInt64>? { Self.of(id) }

    /// Есть ли закрытые функции (S2): без них нет номера Space и режимов со всеми Space.
    static var isAvailable: Bool { connection != nil && displays != nil && spaces != nil }

    private static func of(_ id: CGWindowID) -> Set<UInt64>? {
        guard let connection, let spaces else { return nil }
        let list = spaces(connection(), 7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [NSNumber] ?? []
        return list.isEmpty ? nil : Set(list.map(\.uint64Value))
    }

    /// Space каждого экрана; пусто — функций нет или ответ не разобран.
    func layout() -> [DockSpaceLayout] {
        guard let connection = Self.connection, let displays = Self.displays else { return [] }
        return DockSpaceLayout.parse(displays(connection())?.takeRetainedValue() as? [[String: Any]] ?? [])
    }
}

/// Space одного экрана из ответа `CGSCopyManagedDisplaySpaces`.
package struct DockSpaceLayout: Equatable {
    /// UUID экрана; `main` — один набор на все экраны (отдельные Space для дисплеев выключены, D6).
    package let display: String
    package let currentID: UInt64
    package let current: DockSpaceKey
    /// Номер среди обычных Space, как в Mission Control; у полноэкранного — nil.
    package let number: Int?
    package let all: [DockSpaceKey]
    package static let main = "Main"

    package static func parse(_ displays: [[String: Any]]) -> [DockSpaceLayout] {
        displays.compactMap { entry in
            guard let display = entry["Display Identifier"] as? String, let now = entry["Current Space"] as? [String: Any],
                  let id = (now["id64"] as? NSNumber)?.uint64Value else { return nil }
            let spaces = entry["Spaces"] as? [[String: Any]] ?? []
            func key(_ space: [String: Any]) -> DockSpaceKey { DockSpaceKey(uuid: space["uuid"] as? String ?? "", display: display) }
            let ordinary = spaces.filter { ($0["type"] as? NSNumber)?.intValue ?? 0 == 0 }
            let number = ordinary.firstIndex { ($0["id64"] as? NSNumber)?.uint64Value == id }.map { $0 + 1 }
            return DockSpaceLayout(display: display, currentID: id, current: key(now), number: number, all: spaces.map(key))
        }
    }

    package static func of(_ display: String, in layouts: [DockSpaceLayout]) -> DockSpaceLayout? {
        layouts.first { $0.display == display } ?? layouts.first { $0.display == main }
    }
}
