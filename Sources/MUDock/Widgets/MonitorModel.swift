import Foundation

/// Одно показание, уже словами. `fraction` 0…1 — для дуги и порога; `number` — число без доли (мс, градусы): у него нет
/// естественного «100 %», поэтому дуги нет.
package struct MonitorValue: Equatable, Sendable {
    package let text: String
    package var fraction: Double?
    package var number: Int?
    package var isCharging = false
    package init(_ text: String, fraction: Double? = nil, number: Int? = nil, isCharging: Bool = false) {
        (self.text, self.fraction, self.number, self.isCharging) = (text, fraction, number, isCharging)
    }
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
    @Published package private(set) var values: [MonitorReading: MonitorValue] = [:]
    @Published package private(set) var top: [MonitorTopApp] = []
    package weak var source: MonitorSource?
    private var watched: (readings: Set<MonitorReading>, period: Int) = ([], 0)

    package init() {}

    /// Показания, которые есть на этом Mac. Остальные на панели не занимают места (M5, M6).
    package func shown(_ config: MonitorConfig) -> [MonitorReading] { config.readings.filter { source?.isAvailable($0) ?? false } }

    package func watch(_ readings: Set<MonitorReading>, period: Int) {
        guard readings != watched.readings || !readings.isEmpty && period != watched.period else { return }
        // Панель спряталась или выехала снова: прежние числа остаются до новой выборки.
        watched = (readings, period)
        source?.watch(readings, period: period) { [weak self] in self?.read() }
        if !readings.isEmpty { read() }
    }

    package func watchTop(_ isOn: Bool) {
        source?.watchTop(isOn)
        if !isOn { top = [] } else { top = source?.top ?? [] }
    }

    private func read() {
        guard let source else { return }
        var next: [MonitorReading: MonitorValue] = [:]
        for reading in watched.readings {
            next[reading] = source.value(reading)
        }
        if next != values { values = next }
        if source.top != top { top = source.top }
    }
}
