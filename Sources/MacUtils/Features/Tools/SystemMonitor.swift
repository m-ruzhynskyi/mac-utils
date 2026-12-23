import Charts
import MUL10n
import SwiftUI
import MUCore
import MUDesign
import MUTextEditor

/// «Монитор системы»: процессор, память, диск, сеть, батарея — раз в секунду, пока вкладка открыта.
/// Те же счётчики читает «Монитор» на панели Dock (`DockWidgetsGlue`).
@MainActor
final class SystemMonitorModel: ObservableObject {
    static let shared = SystemMonitorModel()
    static let historyLength = 60

    @Published private(set) var cpu: Double = 0
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var memory: SystemStats.Memory?
    @Published private(set) var memoryHistory: [Double] = []
    @Published private(set) var disk: SystemStats.Disk?
    @Published private(set) var download: Double = 0
    @Published private(set) var upload: Double = 0
    @Published private(set) var downloadHistory: [Double] = []
    @Published private(set) var uploadHistory: [Double] = []
    @Published private(set) var battery: SystemStats.Battery?
    @Published private(set) var thermal = ProcessInfo.processInfo.thermalState
    @Published private(set) var gpu: Double?
    @Published private(set) var temperature: Double?

    let cores = ProcessInfo.processInfo.activeProcessorCount

    /// Для снимков интерфейса: демонстрационные значения, выборка не запускается.
    private(set) var isDemo = false

    static func demo() -> SystemMonitorModel {
        let model = SystemMonitorModel()
        model.isDemo = true
        model.cpu = 0.32
        model.memory = SystemStats.Memory(total: 16 << 30, used: 11 << 30, wired: 2 << 30, compressed: 1 << 30, app: 6 << 30)
        model.disk = SystemStats.Disk(total: 500_000_000_000, available: 210_000_000_000)
        model.download = 2_400_000
        model.upload = 380_000
        model.battery = SystemStats.Battery(percent: 78, charging: false, onAC: true)
        let wave = (0..<historyLength).map { 0.25 + 0.15 * sin(Double($0) / 6) }
        model.cpuHistory = wave
        model.memoryHistory = wave.map { $0 + 0.4 }
        model.downloadHistory = wave.map { $0 * 4_000_000 }
        model.uploadHistory = wave.map { $0 * 600_000 }
        return model
    }

    /// Что считать. Дорогое (видеокарта, датчики) — только когда его кто-то показывает.
    enum Metric: CaseIterable { case cpu, memory, disk, network, battery, thermal, gpu, temperature, clock }
    static let tabMetrics: Set<Metric> = [.cpu, .memory, .disk, .network, .battery, .thermal]
    private struct Watcher { let metrics: Set<Metric>; let period: TimeInterval; let onChange: @MainActor () -> Void; var last: TimeInterval }

    private var watchers: [String: Watcher] = [:]
    private var timer: Timer?
    private var lastTicks: [SystemStats.CPUTicks] = []
    private var lastNetwork: (received: UInt64, sent: UInt64) = (0, 0)
    private var lastSample: [Metric: TimeInterval] = [:]
    private var ready: Set<Metric> = []
    private var users = 0
    private var readsTemperature = false

    /// Общее для вкладок и панели Dock: период — самый частый из нужных, считается только то, что показывают.
    var metrics: Set<Metric> { watchers.values.reduce(into: []) { $0.formUnion($1.metrics) } }
    var period: TimeInterval? { watchers.values.map(\.period).min() }
    var isSampling: Bool { timer != nil }
    /// Есть ли уже настоящее значение: нагрузка и скорость — разница двух снимков.
    func isReady(_ metric: Metric) -> Bool { ready.contains(metric) }

    /// Вкладки включают выборку, пока они на экране (`onScreen`: и закрытие окна тоже выключает).
    func start() {
        users += 1
        if users == 1 { watch("tabs", Self.tabMetrics, period: 1) }
    }

    func stop() {
        users = max(users - 1, 0)
        if users == 0 { watch("tabs", [], period: 1) }
    }

    /// Пустой набор — больше не нужно. `onChange` — не чаще своего периода.
    func watch(_ name: String, _ wanted: Set<Metric>, period: TimeInterval, onChange: @escaping @MainActor () -> Void = {}) {
        guard !isDemo else { return }
        let before = metrics, oldPeriod = self.period
        watchers[name] = wanted.isEmpty ? nil : Watcher(metrics: wanted, period: period, onChange: onChange, last: Self.now)
        let fresh = metrics.subtracting(before)
        if fresh.contains(.cpu) { lastTicks = SystemStats.cpuTicks() }
        if fresh.contains(.network) { lastNetwork = SystemStats.networkBytes() }
        for metric in fresh { lastSample[metric] = Self.now }
        ready.formIntersection(metrics.subtracting(fresh))
        if !fresh.isEmpty { sample(fresh) }
        guard self.period != oldPeriod || (timer == nil) != watchers.isEmpty else { return }
        timer?.invalidate()
        timer = nil
        guard let period = self.period else { return }
        let timer = Timer(timeInterval: period, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer.tolerance = period / 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func tick() {
        sample(metrics)
        let now = Self.now
        for (name, watcher) in watchers where now - watcher.last >= watcher.period * 0.8 {
            watchers[name]?.last = now
            watcher.onChange()
        }
    }

    private func sample(_ metrics: Set<Metric>) {
        let now = Self.now
        // Сразу после включения разницы ещё нет.
        func elapsed(_ metric: Metric) -> TimeInterval? {
            let seconds = now - (lastSample[metric] ?? now)
            guard seconds > 0.2 else { return nil }
            lastSample[metric] = now
            ready.insert(metric)
            return seconds
        }
        if metrics.contains(.cpu), elapsed(.cpu) != nil {
            let ticks = SystemStats.cpuTicks()
            if !lastTicks.isEmpty { cpu = SystemStats.cpuUsage(previous: lastTicks, current: ticks) }
            lastTicks = ticks
        }
        if metrics.contains(.memory) { memory = SystemStats.memory() }
        if metrics.contains(.disk) { disk = SystemStats.disk() }
        if metrics.contains(.network), let seconds = elapsed(.network) {
            let network = SystemStats.networkBytes()
            download = SystemStats.rate(previous: lastNetwork.received, current: network.received, seconds: seconds)
            upload = SystemStats.rate(previous: lastNetwork.sent, current: network.sent, seconds: seconds)
            lastNetwork = network
        }
        if metrics.contains(.battery) { battery = SystemStats.battery() }
        if metrics.contains(.thermal) { thermal = ProcessInfo.processInfo.thermalState }
        if metrics.contains(.gpu) { gpu = SystemStats.gpuUsage() }
        if metrics.contains(.temperature) { readTemperature() }
        // Графики вкладок: точка в секунду, пока их видно.
        guard users > 0 else { return }
        Self.push(cpu, to: &cpuHistory)
        Self.push(memory?.fraction ?? 0, to: &memoryHistory)
        Self.push(download, to: &downloadHistory)
        Self.push(upload, to: &uploadHistory)
    }

    /// Датчиков десятки, опрос не мгновенный — не на главном потоке.
    private func readTemperature() {
        guard !readsTemperature else { return }
        readsTemperature = true
        Task {
            let value = await Task.detached(priority: .utility) { ChipTemperature.read() }.value
            readsTemperature = false
            temperature = value
        }
    }

    static func text(_ thermal: ProcessInfo.ThermalState) -> String {
        switch thermal {
        case .nominal: return L("норма")
        case .fair: return L("повышенный")
        case .serious: return L("высокий")
        case .critical: return L("критический")
        @unknown default: return "—"
        }
    }

    static var uptime: String {
        let seconds = Int(ProcessInfo.processInfo.systemUptime)
        let days = seconds / 86_400, hours = seconds % 86_400 / 3600, minutes = seconds % 3600 / 60
        return days > 0 ? L("%lld д %lld ч", days, hours) : L("%lld ч %lld мин", hours, minutes)
    }

    private static func push(_ value: Double, to history: inout [Double]) {
        history.append(value)
        if history.count > historyLength { history.removeFirst(history.count - historyLength) }
    }
}

struct SystemMonitorView: View {
    @ObservedObject var model: SystemMonitorModel
    var compact = false

    private var columns: [GridItem] { [GridItem(.adaptive(minimum: compact ? 160 : 280), spacing: compact ? 10 : 14)] }

    var body: some View {
        ToolsPageFrame(.monitor, compact: compact) {
            ScrollView {
                LazyVGrid(columns: columns, spacing: compact ? 10 : 14) {
                    MonitorCard(title: L("Процессор"), symbol: "cpu", tint: .dsAccLine,
                                value: percent(model.cpu),
                                detail: L("%lld ядер", model.cores),
                                history: model.cpuHistory, maximum: 1)
                    MonitorCard(title: L("Память"), symbol: "memorychip", tint: .dsBlue,
                                value: model.memory.map { percent($0.fraction) } ?? "—",
                                detail: model.memory.map { L("%@ из %@ · сжато %@", bytes($0.used), bytes($0.total), bytes($0.compressed)) } ?? "",
                                history: model.memoryHistory, maximum: 1)
                    MonitorCard(title: L("Сеть"), symbol: "network", tint: .dsBlue,
                                value: "↓ \(speed(model.download))",
                                detail: "↑ \(speed(model.upload))",
                                history: model.downloadHistory, maximum: nil,
                                secondHistory: model.uploadHistory)
                    diskCard
                    statusCard
                }
                .padding(compact ? 10 : 0)
            }
        }
        .environment(\.compactCards, compact)
        .onScreen { $0 ? model.start() : model.stop() }
    }

    private var diskCard: some View {
        CardShell(title: L("Диск"), symbol: "internaldrive") {
            if let disk = model.disk {
                Text(percent(disk.fraction)).font(CardShell<EmptyView>.valueFont(compact)).foregroundStyle(.dsText).monospacedDigit()
                ProgressBar(value: disk.fraction)
                Text(L("Свободно %@ из %@", bytes(UInt64(disk.available)), bytes(UInt64(disk.total))))
                    .font(DS.Font.rowSub).foregroundStyle(.dsMute)
            } else {
                Text("—").font(DS.Font.rowTitle).foregroundStyle(.dsMute)
            }
        }
    }

    private var statusCard: some View {
        CardShell(title: L("Система"), symbol: "gauge.with.dots.needle.33percent") {
            if let battery = model.battery {
                let power: String = battery.charging ? " · " + L("заряжается") : battery.onAC ? " · " + L("от сети") : ""
                line(L("Батарея %lld %%", battery.percent) + power,
                     symbol: battery.charging ? "battery.100.bolt" : "battery.75")
            }
            line(L("Нагрев: %@", SystemMonitorModel.text(model.thermal)), symbol: "thermometer.medium")
            line(L("Работает %@", SystemMonitorModel.uptime), symbol: "clock")
        }
    }

    private func line(_ text: String, symbol: String) -> some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(.dsMute).frame(width: 20)
                .accessibilityHidden(true)
            Text(text).font(DS.Font.bodyStrong).foregroundStyle(.dsText)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct CompactCardsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var compactCards: Bool {
        get { self[CompactCardsKey.self] }
        set { self[CompactCardsKey.self] = newValue }
    }
}

/// Карточка монитора: в окне — `panel` с обводкой, в панели из строки меню — `field`.
private struct CardShell<Content: View>: View {
    @Environment(\.compactCards) private var compact
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    static func valueFont(_ compact: Bool) -> Font { DS.Font.manrope(compact ? 20 : 28, .heavy, relativeTo: .title) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        VStack(alignment: .leading, spacing: compact ? 5 : 8) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: symbol).font(.system(size: compact ? 12 : 14, weight: .medium)).foregroundStyle(.dsMute)
                    .accessibilityHidden(true)
                Text(title.uppercased()).font(DS.Font.groupLabel).tracking(DS.Font.tracking(0.12, size: 11)).foregroundStyle(.dsMute)
            }
            content
        }
        .frame(maxWidth: .infinity, minHeight: compact ? 96 : 150, alignment: .topLeading)
        .padding(compact ? 12 : 16)
        .background(compact ? Color.dsField : Color.dsPanel, in: shape)
        .overlay { if !compact { shape.strokeBorder(Color.dsLine, lineWidth: 1) } }
        .accessibilityElement(children: .combine)
    }
}

private struct MonitorCard: View {
    @Environment(\.compactCards) private var compact
    let title: String
    let symbol: String
    let tint: Color
    let value: String
    let detail: String
    let history: [Double]
    /// nil — шкала по максимуму истории (для сети).
    let maximum: Double?
    var secondHistory: [Double]? = nil

    var body: some View {
        CardShell(title: title, symbol: symbol) {
            Text(value).font(CardShell<EmptyView>.valueFont(compact)).foregroundStyle(.dsText).monospacedDigit()
            Text(detail).font(DS.Font.rowSub).foregroundStyle(.dsMute).lineLimit(1)
            Chart {
                ForEach(Array(history.enumerated()), id: \.offset) { index, point in
                    AreaMark(x: .value("t", index), y: .value("v", point))
                        .foregroundStyle(tint.opacity(0.18))
                    LineMark(x: .value("t", index), y: .value("v", point))
                        .foregroundStyle(tint)
                }
                if let secondHistory {
                    ForEach(Array(secondHistory.enumerated()), id: \.offset) { index, point in
                        LineMark(x: .value("t", index), y: .value("up", point), series: .value("s", "up"))
                            .foregroundStyle(Color.dsRec)
                    }
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartXScale(domain: 0...(SystemMonitorModel.historyLength - 1))
            .chartYScale(domain: 0...yMax)
            .frame(height: compact ? 28 : 54)
        }
    }

    private var yMax: Double {
        if let maximum { return maximum }
        return max((history + (secondHistory ?? [])).max() ?? 1, 1024)
    }
}

// MARK: - Форматирование

func percent(_ fraction: Double) -> String {
    L("%lld %%", Int((fraction * 100).rounded()))
}

func bytes(_ value: UInt64) -> String {
    MUL10n.bytes(Int64(clamping: value), memory: true)
}

func speed(_ bytesPerSecond: Double) -> String {
    L("%@/с", MUL10n.bytes(Int64(max(0, bytesPerSecond))))
}
