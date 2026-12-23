import Foundation

/// Одно показание, уже словами. `fraction` 0…1 — для полоски и порога, `level` — для графика (шкала — по своей истории).
package struct MonitorValue: Equatable, Sendable {
    package let text: String
    package var fraction: Double?
    package var level: Double?
    package init(_ text: String, fraction: Double? = nil, level: Double? = nil) { self.text = text; self.fraction = fraction; self.level = level }
}

package struct MonitorTopApp: Equatable, Sendable {
    package let name: String
    package let load: String
    package init(name: String, load: String) { self.name = name; self.load = load }
}

/// Откуда берутся показания (M7): подключает приложение, модуль Dock о «Мониторе системы» не знает.
@MainActor
package protocol MonitorSource: AnyObject {
    /// nil — показания на этом Mac нет (датчики, батарея) или ПК не настроен.
    func isAvailable(_ reading: MonitorReading) -> Bool
    /// Считать только это и с этим периодом; пустой набор — остановиться (M4).
    func watch(_ readings: Set<MonitorReading>, period: Int, onChange: @escaping @MainActor () -> Void)
    func value(_ reading: MonitorReading) -> MonitorValue?
    /// Самые тяжёлые программы — пока открыт их список.
    func watchTop(_ isOn: Bool)
    var top: [MonitorTopApp] { get }
    func openTaskManager()
}

/// «Монитор» на панели: один на все экраны.
@MainActor
package final class MonitorModel: ObservableObject {
    package static let historyLength = 30
    @Published package private(set) var values: [MonitorReading: MonitorValue] = [:]
    @Published package private(set) var history: [MonitorReading: [Double]] = [:]
    @Published package private(set) var top: [MonitorTopApp] = []
    package weak var source: MonitorSource?
    private var watched: (readings: Set<MonitorReading>, period: Int) = ([], 0)

    package init() {}

    /// Показания, которые есть на этом Mac. Остальные на панели не занимают места (M5, M6).
    package func shown(_ config: MonitorConfig) -> [MonitorReading] { config.readings.filter { source?.isAvailable($0) ?? false } }

    package func watch(_ readings: Set<MonitorReading>, period: Int) {
        guard readings != watched.readings || !readings.isEmpty && period != watched.period else { return }
        // Панель спряталась или выехала снова: прежние числа и график остаются, точку в график добавит новая выборка.
        let isResumed = watched.readings.isEmpty
        watched = (readings, period)
        source?.watch(readings, period: period) { [weak self] in self?.read(adds: true) }
        if !readings.isEmpty { read(adds: !isResumed) }
    }

    package func watchTop(_ isOn: Bool) {
        source?.watchTop(isOn)
        if !isOn { top = [] } else { top = source?.top ?? [] }
    }

    private func read(adds: Bool) {
        guard let source else { return }
        var next: [MonitorReading: MonitorValue] = [:]
        for reading in watched.readings {
            guard let value = source.value(reading) else { continue }
            next[reading] = value
            guard adds, let level = value.level ?? value.fraction else { continue }
            var line = history[reading] ?? []
            line.append(level)
            history[reading] = Array(line.suffix(Self.historyLength))
        }
        if next != values { values = next }
        if source.top != top { top = source.top }
    }
}
