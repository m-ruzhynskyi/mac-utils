import Foundation
import MUStreamCore

/// Список ПК окремої MU Stream разом із ключами зв’язування: «Видалити» забуває й ключ,
/// зв’язані поза списком (зокрема через Mac Utils) додаються. Сам список зберігає той, хто дав `write`.
@MainActor
public final class HostBook {
    public private(set) var list: SavedHosts
    private let store: HostStore
    private let write: (Data) -> Void

    /// `saved` — збережений список; `nil` — перший запуск версії зі списком: перехід зі старих адреси й параметрів.
    public init(store: HostStore, saved: Data?, lastHost: String, lastSettings: StreamSettings, now: Date = Date(), write: @escaping (Data) -> Void) {
        (self.store, self.write) = (store, write)
        if let saved, let list = try? JSONDecoder().decode(SavedHosts.self, from: saved) {
            self.list = list
            refresh(settings: lastSettings)
        } else {
            list = SavedHosts.migrate(lastHost: lastHost, lastSettings: lastSettings, paired: store.paired(), now: now)
            save()
        }
    }

    /// Додати зв’язані поза списком; новим — параметри останнього.
    public func refresh(settings: StreamSettings) {
        let before = list
        list.merge(store.paired(), settings: settings)
        if list != before { save() }
    }

    public func pairing(_ address: String) -> HostStore.Host? { HostAddress(address).flatMap(store.host) }

    @discardableResult
    public func add(_ address: String, name: String, fallback: StreamSettings) -> SavedHost {
        let host = list.add(address, name: name, fallback: fallback)
        save()
        return host
    }

    public func used(_ address: String, settings: StreamSettings, at time: Date = Date()) {
        list.used(address, settings: settings, at: time)
        save()
    }

    public func rename(_ address: String, to name: String) {
        list.rename(address, to: name)
        save()
    }

    /// Зі списку разом із ключем: наступного разу знадобиться PIN.
    public func remove(_ address: String) throws {
        list.remove(address)
        save()
        if let key = HostAddress(address) { try store.forget(key) }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(list) { write(data) }
    }
}
