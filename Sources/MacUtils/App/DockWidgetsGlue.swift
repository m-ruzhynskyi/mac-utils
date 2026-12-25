import Combine
import Foundation
import MUCore
import MUDock
import MUL10n
import MUPCStatus

/// Показания для «Монитора» на панели Dock: из «Монитора системы», «Диспетчера задач» и статуса ПК.
@MainActor
final class DockWidgetsGlue: MonitorSource {
    static let shared = DockWidgetsGlue()
    /// Подключение наружу — только пока выбран «Пинг интернета»: порт открыли и сразу закрыли, ничего не отправляем.
    static let internetHost = "1.1.1.1"
    static let internetPeriod: TimeInterval = 10

    private let stats: SystemMonitorModel
    private let tasks: TaskManagerModel
    private let pc: PCStatusMonitor
    private let probe: PCPortProbing
    private var readings: Set<MonitorReading> = []
    private var isTopOpen = false
    private var topWatch: AnyCancellable?
    private(set) var top: [MonitorTopApp] = []
    private var internet: Task<Void, Never>?
    private var internetPing: Int?
    private var internetAt: Date?
    private var onChange: @MainActor () -> Void = {}

    init(stats: SystemMonitorModel? = nil, tasks: TaskManagerModel? = nil, pc: PCStatusMonitor? = nil, probe: PCPortProbing = TCPPortProbe()) {
        self.stats = stats ?? .shared; self.tasks = tasks ?? .shared; self.pc = pc ?? PCStatusCenter.monitor; self.probe = probe
    }

    /// Вместе с Dock: пока виджетов нет, ничего не считается.
    func connect() {
        DockWidgetsCenter.shared.monitor.source = self
        DockWidgetsCenter.shared.music.source = DockMusicGlue.shared
        DockController.shared.widgets = DockWidgetsCenter.shared
    }

    // MARK: MonitorSource

    func isAvailable(_ reading: MonitorReading) -> Bool {
        switch reading {
        case .battery: return Self.hasBattery
        case .temperature: return ChipTemperature.isAvailable
        case .gpu: return Self.hasGPU
        // Функция «ПК» выключена — проверок нет, и показывать нечего.
        case .pcPing, .pcPower: return pc.target != nil && pc.isStarted
        default: return true
        }
    }

    private static let hasBattery = SystemStats.battery() != nil
    private static let hasGPU = SystemStats.gpuUsage() != nil

    func watch(_ readings: Set<MonitorReading>, period: Int, onChange: @escaping @MainActor () -> Void) {
        self.readings = readings
        self.onChange = onChange
        stats.watch("dock", Self.metrics(readings), period: TimeInterval(period)) { [weak self] in self?.onChange() }
        syncTop()
        syncInternet()
    }

    static func metrics(_ readings: Set<MonitorReading>) -> Set<SystemMonitorModel.Metric> {
        Set(readings.compactMap {
            switch $0 {
            case .cpu: return .cpu
            case .memory, .compressed: return .memory
            case .gpu: return .gpu
            case .battery: return .battery
            case .thermal: return .thermal
            case .temperature: return .temperature
            case .disk: return .disk
            case .download, .upload: return .network
            // Своего счётчика нет, но панель надо обновлять: таймер тот же.
            case .uptime, .pcPing, .pcPower: return .clock
            case .top, .internetPing: return nil
            }
        })
    }

    func value(_ reading: MonitorReading) -> MonitorValue? {
        // Доля — в целых процентах, как и показывается: иначе плитка перерисовывалась бы из-за невидимых сотых.
        func share(_ value: Double) -> MonitorValue { MonitorValue(percent(value), fraction: (value * 100).rounded() / 100) }
        switch reading {
        case .cpu: return stats.isReady(.cpu) ? share(stats.cpu) : nil
        case .memory: return stats.memory.map { share($0.fraction) }
        case .gpu: return stats.gpu.map(share)
        case .compressed: return stats.memory.map { MonitorValue(bytes($0.compressed)) }
        case .top: return top.first.map { MonitorValue($0.name) }
        case .battery: return stats.battery.map { MonitorValue(percent(Double($0.percent) / 100) + ($0.charging ? " ⚡" : ""), fraction: Double($0.percent) / 100, isCharging: $0.charging) }
        case .thermal: return MonitorValue(SystemMonitorModel.text(stats.thermal))
        case .temperature: return stats.temperature.map { MonitorValue("\(Int($0.rounded()))°", number: Int($0.rounded())) }
        case .disk: return stats.disk.map { MonitorValue(bytes(UInt64(max($0.available, 0)))) }
        case .uptime: return MonitorValue(SystemMonitorModel.uptime)
        case .download: return stats.isReady(.network) ? MonitorValue(speed(stats.download)) : nil
        case .upload: return stats.isReady(.network) ? MonitorValue(speed(stats.upload)) : nil
        case .internetPing: return internetPing.map { MonitorValue(L("%lld мс", $0), number: $0) }
        case .pcPing:
            guard pc.target != nil else { return nil }
            return pc.pingMs.map { MonitorValue(L("%lld мс", $0), number: $0) } ?? MonitorValue(pc.state == .checking ? "…" : L("нет связи"))
        case .pcPower: return pc.target == nil ? nil : pc.targetLink.power.map { MonitorValue($0) }
        }
    }

    func watchTop(_ isOn: Bool) {
        isTopOpen = isOn
        syncTop()
    }

    func openTaskManager() { ToolsWindowController.shared.show(.tasks) }

    // MARK: Программы

    private func syncTop() {
        let isNeeded = isTopOpen || readings.contains(.top)
        guard isNeeded != (topWatch != nil) else { return }
        if isNeeded {
            top = []
            tasks.viewerChanged(true)
            // Первая выборка — нагрузка за всё время с прошлого просмотра, она никому не нужна.
            topWatch = tasks.$rows.dropFirst().sink { [weak self] rows in
                MainActor.assumeIsolated {
                    self?.top = Self.top(rows)
                    self?.onChange()
                }
            }
        } else {
            // Список остаётся: панель спряталась ненадолго.
            topWatch = nil
            tasks.viewerChanged(false)
        }
    }

    static func top(_ rows: [ProcessRow]) -> [MonitorTopApp] {
        ProcessMath.sorted(rows.filter { $0.statsKnown && $0.cpu > 0 }, by: .cpu).prefix(3).map { MonitorTopApp(name: $0.name, load: percent($0.cpu / 100)) }
    }

    // MARK: Пинг интернета

    static func internetPause(last: Date?, now: Date) -> TimeInterval {
        guard let last else { return 0 }
        return min(max(internetPeriod - now.timeIntervalSince(last), 0), internetPeriod)
    }

    private func syncInternet() {
        let isNeeded = readings.contains(.internetPing)
        guard isNeeded != (internet != nil) else { return }
        internet?.cancel()
        internet = nil
        guard isNeeded else { return }
        internet = Task { [weak self, probe] in
            while true {
                // Автоскрытие запускает это при каждом появлении панели: чаще раза в 10 с всё равно не подключаемся.
                let wait = Self.internetPause(last: self?.internetAt, now: Date())
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled, let self else { return }
                internetAt = Date()
                internetPing = await probe.probe(host: Self.internetHost, port: 443, timeout: 3)
                guard !Task.isCancelled else { return }
                onChange()
            }
        }
    }
}
