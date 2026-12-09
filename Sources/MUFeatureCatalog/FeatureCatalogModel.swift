import Combine
import Foundation

/// Включённые функции для интерфейса: публикует изменения, когда меняется набор включённого (по `UserDefaults`).
@MainActor
package final class FeatureCatalogModel: ObservableObject {
    @Published package private(set) var enabled: Set<String>
    package let catalog: FeatureCatalog
    /// Набор включённого изменился (после записи в настройки): приложение пересинхронизирует сочетания и службы.
    package var onChange: [(_ turnedOff: Set<String>, _ turnedOn: Set<String>) -> Void] = []
    private var observer: NSObjectProtocol?

    package init(catalog: FeatureCatalog) {
        self.catalog = catalog
        enabled = catalog.enabledIDs
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: catalog.defaults,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    /// Пересчитать (в приложении — на каждое изменение настроек; в тестах — вручную).
    package func refresh() {
        let now = catalog.enabledIDs
        guard now != enabled else { return }
        let off = enabled.subtracting(now), on = now.subtracting(enabled)
        enabled = now
        for handler in onChange { handler(off, on) }
    }

    package func isOn(_ id: String) -> Bool { enabled.contains(id) }

    package func setOn(_ id: String, _ on: Bool) {
        guard let feature = catalog.feature(id) else { return }
        catalog.setOn(feature, on)
        refresh()
    }
}
