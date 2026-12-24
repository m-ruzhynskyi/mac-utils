import CoreGraphics
import Foundation

/// Кусочек чужого окна на панели Dock (W1–W8).
package struct MiniWindowConfig: Codable, Equatable, Identifiable, Sendable {
    package enum Size: String, Codable, CaseIterable, Sendable { case small, medium, large }
    package enum Click: String, Codable, CaseIterable, Sendable { case open, zoom }
    package enum Signal: String, Codable, CaseIterable, Sendable { case changed, frozen, none }

    package var id = UUID()
    package var bundleID: String
    package var appName: String
    package var title: String
    /// Окно и программа, где его видели: пока программа не перезапущена, ищем только по ним (W5).
    package var windowID: CGWindowID
    package var pid: pid_t
    /// Нужная часть в долях окна, начало вверху слева: переживает изменение размера (W1).
    package var crop = MiniWindowConfig.whole
    package var size = Size.medium
    /// До 15 кадров в секунду; иначе один (W3).
    package var isSmooth = false
    package var click = Click.open
    package var signal = Signal.none
    /// За чем следить при «Изменилась», в долях окна; nil — за тем же, что на плитке.
    package var watch: CGRect?
    /// Клетки области, перемены в которых не замечаем: их указал человек. Это места, а не картинка.
    package var ignored: [Int] = []
    /// Панель спрятана — следим дальше, а о перемене говорит метка у края.
    package var watchesHidden = true
    /// Область обвели сочетанием: убирающее сочетание снимает такие плитки.
    package var isArea = false
    /// Ширина к высоте того, что видно на плитке: по ней длина плитки. nil — окна ещё не видели.
    package var aspect: CGFloat?
    /// Экран (UUID), на панели которого стоит плитка; nil — на всех.
    package var display: String?

    package static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    package init(bundleID: String, appName: String, title: String, windowID: CGWindowID, pid: pid_t) {
        self.bundleID = bundleID; self.appName = appName; self.title = title; self.windowID = windowID; self.pid = pid
    }

    /// Обязательна только программа: новое или незнакомое поле другой версии не должно стереть плитку.
    package init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { ((try? box.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
        bundleID = try box.decode(String.self, forKey: .bundleID)
        id = value(.id, UUID())
        appName = value(.appName, bundleID)
        title = value(.title, "")
        windowID = value(.windowID, 0)
        pid = value(.pid, 0)
        // Рамка вне окна — испорченная. Хорошую не пересчитываем: доли сдвигались бы при каждой загрузке.
        crop = Self.part(value(.crop, Self.whole)) ?? Self.whole
        watch = value(.watch, CGRect?.none).flatMap(Self.part)
        ignored = value(.ignored, [])
        watchesHidden = value(.watchesHidden, true)
        size = value(.size, .medium)
        isSmooth = value(.isSmooth, false)
        click = value(.click, .open)
        signal = value(.signal, .none)
        display = value(.display, nil)
        isArea = value(.isArea, false)
        aspect = value(.aspect, CGFloat?.none).flatMap { MiniWindowMetrics.aspects.contains($0) ? $0 : nil }
    }

    private static func part(_ part: CGRect) -> CGRect? {
        let smallest = MiniWindowCrop.minSide / 2
        return whole.insetBy(dx: -0.001, dy: -0.001).contains(part) && part.width >= smallest && part.height >= smallest ? part : nil
    }

    package var name: String { title.isEmpty ? appName : title }
    package var watched: CGRect { watch ?? crop }
    /// Плитка слежения: её снимает убирающее сочетание.
    package var isWatching: Bool { isArea || signal == .changed }
    /// Что видно на плитке. «Показывать» не обведено (всё окно), а «Следить» обведено — показываем то, за чем следим.
    package var shown: CGRect { signal == .changed && crop == Self.whole ? watched : crop }
}

/// Показания «Монитора» (раздел 9 ТЗ). Порядок — порядок в настройках.
package enum MonitorReading: String, Codable, CaseIterable, Sendable {
    case cpu, memory, gpu, compressed, top
    case battery, thermal, temperature, disk, uptime
    case download, upload, internetPing, pcPing, pcPower

    package enum Group: CaseIterable, Sendable { case load, hardware, network }

    package var group: Group {
        switch self {
        case .cpu, .memory, .gpu, .compressed, .top: return .load
        case .battery, .thermal, .temperature, .disk, .uptime: return .hardware
        case .download, .upload, .internetPing, .pcPing, .pcPower: return .network
        }
    }

    /// Краснеют от порога только они (M2).
    package var hasAlert: Bool { self == .cpu || self == .memory || self == .gpu }
    /// Доля от целого: только у неё есть честная дуга.
    package var hasScale: Bool { hasAlert || self == .battery }
    package var needsPC: Bool { self == .pcPing || self == .pcPower }
}

package struct MonitorConfig: Codable, Equatable, Sendable {
    package static let maxReadings = 6
    package static let periods = [1, 2, 5]
    /// 0 — никогда.
    package static let alerts = [80, 90, 0]

    /// В порядке включения; пусто — монитора на панели нет.
    package var readings: [MonitorReading] = []
    package var alert = 80
    package var period = 2

    package init() {}

    package init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? box.decodeIfPresent([String].self, forKey: .readings)) ?? []
        for reading in raw.compactMap(MonitorReading.init) where !readings.contains(reading) && readings.count < Self.maxReadings { readings.append(reading) }
        if let value = try? box.decodeIfPresent(Int.self, forKey: .alert), Self.alerts.contains(value) { alert = value }
        if let value = try? box.decodeIfPresent(Int.self, forKey: .period), Self.periods.contains(value) { period = value }
    }

    /// Включить последним или убрать. Седьмое не добавляется.
    package mutating func toggle(_ reading: MonitorReading) {
        if let index = readings.firstIndex(of: reading) { readings.remove(at: index) } else if readings.count < Self.maxReadings { readings.append(reading) }
    }

    package func isHigh(_ reading: MonitorReading, _ fraction: Double?) -> Bool {
        guard alert > 0, reading.hasAlert, let fraction else { return false }
        return (fraction * 100).rounded() >= Double(alert)
    }
}

/// Всё о виджетах одной записью. По умолчанию пусто: сами собой виджеты не появляются.
package struct DockWidgetSettings: Codable, Equatable, Sendable {
    package static let maxWindows = 3
    package var windows: [MiniWindowConfig] = []
    package var monitor = MonitorConfig()
    package var music = false
    /// Где на каждом экране (UUID) стояло вытащенное окно плитки: от угла видимой части экрана.
    package var popouts: [String: [String: CGRect]] = [:]

    package init() {}

    package init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        // Одна испорченная плитка не должна унести остальные.
        windows = Array(((try? box.decodeIfPresent([Safe<MiniWindowConfig>].self, forKey: .windows)) ?? []).compactMap(\.value).prefix(Self.maxWindows))
        monitor = (try? box.decodeIfPresent(MonitorConfig.self, forKey: .monitor)) ?? MonitorConfig()
        music = (try? box.decodeIfPresent(Bool.self, forKey: .music)) ?? false
        popouts = ((try? box.decodeIfPresent([String: [String: CGRect]].self, forKey: .popouts)) ?? [:]).mapValues { $0.filter { Self.isPlace($0.value) } }
    }

    /// Испорченный размер не должен дать окно, которого не видно.
    private static func isPlace(_ rect: CGRect) -> Bool {
        [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) && rect.width >= 100 && rect.height >= MiniWindowPopout.bar + 10
    }

    private struct Safe<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }
}

package struct DockWidgetStore {
    package static let key = "dockWidgets"
    private let defaults: UserDefaults
    package init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    package func load() -> DockWidgetSettings {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(DockWidgetSettings.self, from: $0) } ?? DockWidgetSettings()
    }

    package func save(_ settings: DockWidgetSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
