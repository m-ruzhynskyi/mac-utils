import Foundation

/// Збережені ПК окремої MU Stream: назва, адреса, свої параметри, коли підключалися востаннє. Без системи.
/// Під керуванням Mac Utils список не показується й не змінюється (адресу дає Mac Utils).
public struct SavedHost: Codable, Equatable, Sendable {
    /// Порожня — показуємо назву, яку повідомив ПК, або адресу.
    public var name: String
    public var address: String
    public var settings: StreamSettings
    public var lastUsed: Date?

    public init(name: String = "", address: String, settings: StreamSettings, lastUsed: Date? = nil) {
        (self.name, self.address, self.settings, self.lastUsed) = (name, address, settings, lastUsed)
    }
}

public struct SavedHosts: Codable, Equatable, Sendable {
    /// Спершу ті, до кого підключалися (останній — першим), далі решта в порядку додавання.
    public private(set) var hosts: [SavedHost] = []

    public init(hosts: [SavedHost] = []) {
        self.hosts = []
        for host in hosts where HostAddress(host.address) != nil && index(of: host.address) == nil { self.hosts.append(host) }
        sort()
    }

    /// Зв’язаний ПК із файлу ключів: адреса й назва, яку він повідомив.
    public struct Paired: Equatable, Sendable {
        public var address: String, name: String
        public init(address: String, name: String) { (self.address, self.name) = (address, name) }
    }

    /// Перший запуск версії зі списком: збережена адреса (останній ПК, вибраний) і всі зв’язані ПК стають списком;
    /// у всіх — збережені параметри. Нічого не губиться: старі ключі налаштувань лишаються як були.
    public static func migrate(lastHost: String, lastSettings: StreamSettings, paired: [Paired], now: Date) -> SavedHosts {
        var list = SavedHosts()
        if HostAddress(lastHost) != nil { list.used(lastHost, settings: lastSettings, at: now) }
        list.merge(paired, settings: lastSettings)
        return list
    }

    /// Та сама адреса: ім’я без різниці регістру й той самий порт.
    public static func same(_ a: String, _ b: String) -> Bool {
        guard let x = HostAddress(a), let y = HostAddress(b) else { return a == b }
        return x.host.lowercased() == y.host.lowercased() && x.port == y.port
    }

    public func index(of address: String) -> Int? { hosts.firstIndex { Self.same($0.address, address) } }
    public func host(_ address: String) -> SavedHost? { index(of: address).map { hosts[$0] } }

    /// Вибраний за замовчуванням: той, до якого підключалися востаннє.
    public var last: SavedHost? { hosts.first }

    /// Новий ПК бере параметри останнього. Уже є — лишається як був (назву можна дати нову).
    /// Не адреса (`--connect "Work PC"`) — у список не потрапляє.
    @discardableResult
    public mutating func add(_ address: String, name: String = "", fallback: StreamSettings = StreamSettings()) -> SavedHost {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard HostAddress(address) != nil else { return SavedHost(name: name, address: address, settings: last?.settings ?? fallback) }
        if let i = index(of: address) {
            if !name.isEmpty { hosts[i].name = name }
            return hosts[i]
        }
        let host = SavedHost(name: name, address: address.trimmingCharacters(in: .whitespacesAndNewlines), settings: last?.settings ?? fallback)
        hosts.append(host)
        sort()
        return host
    }

    /// Підключилися: параметри цього ПК і час; ПК стає першим. Немає в списку — додається.
    public mutating func used(_ address: String, settings: StreamSettings, at time: Date) {
        guard HostAddress(address) != nil else { return }
        if index(of: address) == nil { add(address, fallback: settings) }
        guard let i = index(of: address) else { return }
        hosts[i].settings = settings
        hosts[i].lastUsed = time
        sort()
    }

    public mutating func rename(_ address: String, to name: String) {
        guard let i = index(of: address) else { return }
        hosts[i].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public mutating func remove(_ address: String) {
        hosts.removeAll { Self.same($0.address, address) }
    }

    /// Зв’язані поза списком (зокрема через Mac Utils: ключ один на обидва режими) — додати в кінець.
    public mutating func merge(_ paired: [Paired], settings: StreamSettings) {
        for item in paired where index(of: item.address) == nil {
            hosts.append(SavedHost(address: item.address, settings: last?.settings ?? settings))
        }
        sort()
    }

    private mutating func sort() {
        let order = Dictionary(hosts.enumerated().map { ($0.element.address.lowercased(), $0.offset) }, uniquingKeysWith: { first, _ in first })
        hosts.sort { a, b in
            switch (a.lastUsed, b.lastUsed) {
            case let (x?, y?): x > y
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): order[a.address.lowercased(), default: 0] < order[b.address.lowercased(), default: 0]
            }
        }
    }
}
