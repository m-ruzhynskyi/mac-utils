import Foundation
import MUDesign

/// Какие функции включены и как их включать и выключать. Без интерфейса и без знания о самих функциях.
/// `UserDefaults` потокобезопасен; описания неизменяемы.
package struct FeatureCatalog: @unchecked Sendable {
    package let features: [FeatureDescriptor]
    package let defaults: UserDefaults

    /// Запомненные значения `keys` и `serviceKeys` выключенных функций: `{ id: { ключ: значение } }`.
    package static let savedKey = "featureCatalog.saved"
    /// Перенос настроек уже сделан (на этом Mac каталог уже был).
    package static let migratedKey = "featureCatalog.migrated"

    package init(features: [FeatureDescriptor], defaults: UserDefaults = .standard) {
        precondition(Set(features.map(\.id)).count == features.count, "повторяющиеся id функций")
        let sections = features.compactMap(\.section)
        precondition(Set(sections).count == sections.count, "у раздела больше одной функции")
        self.features = features
        self.defaults = defaults
    }

    // MARK: Поиск описаний

    package func feature(_ id: String) -> FeatureDescriptor? { features.first { $0.id == id } }
    package func feature(for section: SettingsSection) -> FeatureDescriptor? { features.first { $0.section == section } }
    package func feature(forHotKey id: UInt32) -> FeatureDescriptor? { features.first { $0.hotKeyIDs.contains(id) } }

    // MARK: Состояние

    package func isOn(_ feature: FeatureDescriptor) -> Bool {
        feature.keys.contains { defaults.bool(forKey: $0) }
    }

    package func isOn(_ id: String) -> Bool { feature(id).map(isOn) ?? true }

    /// Включённые функции (их `id`).
    package var enabledIDs: Set<String> { Set(features.filter(isOn).map(\.id)) }

    /// Раздел виден в настройках, поиске и панели: у него нет функции (общие разделы) или функция включена.
    package func isVisible(_ section: SettingsSection) -> Bool {
        feature(for: section).map(isOn) ?? true
    }

    /// Сочетание можно регистрировать: оно ничьё или его функция включена.
    package func allowsHotKey(_ id: UInt32) -> Bool {
        feature(forHotKey: id).map(isOn) ?? true
    }

    /// Включить или выключить. Выключение запоминает `keys` и `serviceKeys` и ставит им `false`; включение возвращает
    /// запомненное, а если включённым ничего не оказалось — включает первый ключ.
    package func setOn(_ feature: FeatureDescriptor, _ on: Bool) {
        guard on != isOn(feature) else { return }
        var saved = defaults.dictionary(forKey: Self.savedKey) ?? [:]
        let all = feature.keys + feature.serviceKeys
        if on {
            if let values = saved[feature.id] as? [String: Bool] {
                for key in all { if let value = values[key] { defaults.set(value, forKey: key) } }
            }
            saved[feature.id] = nil
            if !isOn(feature) { defaults.set(true, forKey: feature.keys[0]) }
        } else {
            var values: [String: Bool] = [:]
            for key in all { values[key] = defaults.bool(forKey: key) }
            saved[feature.id] = values
            for key in all { defaults.set(false, forKey: key) }
        }
        if saved.isEmpty { defaults.removeObject(forKey: Self.savedKey) } else { defaults.set(saved, forKey: Self.savedKey) }
    }

    // MARK: Умолчания и перенос

    /// Умолчания своих ключей (чистая установка). Вызывать после `Pref.register`.
    package func registerDefaults() {
        var values: [String: Any] = [:]
        for feature in features where feature.ownsKey { values[feature.keys[0]] = feature.freshDefault }
        defaults.register(defaults: values)
    }

    /// Один раз при первом запуске версии с каталогом. У того, кто обновился, ничего не пропадает:
    /// - функции со своим новым ключом раньше были всегда — они включены;
    /// - прежние выключатели записываются явно с теми значениями, что действуют сейчас (иначе будущая смена умолчаний
    ///   изменила бы набор включённого у тех, кто их не трогал).
    /// На чистой установке ничего не пишет, только отмечает, что перенос сделан. Возвращает записанные ключи.
    @discardableResult
    package func migrateIfNeeded(existingInstall: Bool, persistedKeys: Set<String>) -> [String] {
        guard !defaults.bool(forKey: Self.migratedKey) else { return [] }
        defer { defaults.set(true, forKey: Self.migratedKey) }
        guard existingInstall else { return [] }
        var written: [String] = []
        for feature in features {
            if feature.ownsKey {
                guard !persistedKeys.contains(feature.keys[0]) else { continue }
                defaults.set(true, forKey: feature.keys[0])
                written.append(feature.keys[0])
            } else {
                for key in feature.keys where !persistedKeys.contains(key) {
                    defaults.set(defaults.bool(forKey: key), forKey: key)
                    written.append(key)
                }
            }
        }
        return written
    }
}
