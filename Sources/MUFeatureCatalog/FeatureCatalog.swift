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
    /// Функции, выключенные вместе с той, без которой не работают (`requires`): вернутся, когда её включат.
    package static let cascadedKey = "featureCatalog.cascaded"
    /// Чистая установка, набор ещё не выбран и человек сам ничего не включал и не выключал: только тогда наборы первого
    /// запуска ставят «ровно выбранное». Иначе они только добавляют — ничего не выключают.
    package static let presetsPendingKey = "featureCatalog.presetsPending"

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

    /// Включена: включён хоть один её ключ и включены функции, без которых она не работает.
    package func isOn(_ feature: FeatureDescriptor) -> Bool {
        keysOn(feature) && feature.requires.allSatisfy { isOn($0) }
    }

    private func keysOn(_ feature: FeatureDescriptor) -> Bool { feature.keys.contains { defaults.bool(forKey: $0) } }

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
    /// Зависимые (`requires`): выключение выключает и их (вернутся при включении), включение включает то, без чего
    /// функция не работает.
    package func setOn(_ feature: FeatureDescriptor, _ on: Bool) {
        // Человек сам переключил — наборы первого запуска больше ничего не выключают.
        defaults.removeObject(forKey: Self.presetsPendingKey)
        apply(feature, on)
    }

    private func apply(_ feature: FeatureDescriptor, _ on: Bool) {
        var cascaded = Set(defaults.stringArray(forKey: Self.cascadedKey) ?? [])
        if cascaded.remove(feature.id) != nil { storeCascaded(cascaded) }
        if on {
            for id in feature.requires { if let required = self.feature(id), !isOn(required) { apply(required, true) } }
            guard !keysOn(feature) else { return }
            switchKeys(feature, on: true)
            // Вернуть зависимые, выключенные вместе с этой.
            var left = Set(defaults.stringArray(forKey: Self.cascadedKey) ?? [])
            for dependent in features where left.contains(dependent.id) && dependent.requires.contains(feature.id) {
                left.remove(dependent.id); storeCascaded(left)
                apply(dependent, true)
            }
        } else {
            guard keysOn(feature) else { return }
            var left = Set(defaults.stringArray(forKey: Self.cascadedKey) ?? [])
            for dependent in features where dependent.requires.contains(feature.id) && keysOn(dependent) {
                apply(dependent, false)
                left.insert(dependent.id)
            }
            storeCascaded(left)
            switchKeys(feature, on: false)
        }
    }

    private func storeCascaded(_ ids: Set<String>) {
        if ids.isEmpty { defaults.removeObject(forKey: Self.cascadedKey) } else { defaults.set(ids.sorted(), forKey: Self.cascadedKey) }
    }

    /// Выключение запоминает `keys` и `serviceKeys` и ставит им `false`; включение возвращает запомненное, а если
    /// включённым ничего не оказалось — включает первый ключ.
    private func switchKeys(_ feature: FeatureDescriptor, on: Bool) {
        var saved = defaults.dictionary(forKey: Self.savedKey) ?? [:]
        let all = feature.keys + feature.serviceKeys
        if on {
            if let values = saved[feature.id] as? [String: Bool] {
                for key in all { if let value = values[key] { defaults.set(value, forKey: key) } }
            }
            saved[feature.id] = nil
            if !keysOn(feature) { defaults.set(true, forKey: feature.keys[0]) }
        } else {
            var values: [String: Bool] = [:]
            for key in all { values[key] = defaults.bool(forKey: key) }
            saved[feature.id] = values
            for key in all { defaults.set(false, forKey: key) }
        }
        if saved.isEmpty { defaults.removeObject(forKey: Self.savedKey) } else { defaults.set(saved, forKey: Self.savedKey) }
    }

    // MARK: Разрешения

    /// Разрешения, которые попросят функции `ids` (без повторов, в порядке `FeaturePermission.allCases`).
    package func permissions(of ids: some Sequence<String>) -> [FeaturePermission] {
        let wanted = Set(ids.compactMap { feature($0) }.flatMap(\.permissions))
        return FeaturePermission.allCases.filter(wanted.contains)
    }

    /// Разрешения, нужные включённым функциям.
    package var enabledPermissions: [FeaturePermission] { permissions(of: enabledIDs) }

    /// Включённые функции, которым нужно разрешение `permission` (в порядке каталога).
    package func enabledFeatures(needing permission: FeaturePermission) -> [FeatureDescriptor] {
        features.filter { $0.permissions.contains(permission) && isOn($0) }
    }

    // MARK: Наборы

    /// Наборы первого запуска. На чистой установке, пока человек ничего не менял (`presetsPendingKey`), — ровно выбранное
    /// (`ids`), прочее выключено; иначе (обновившийся, или уже включал сам) — только включить выбранное, ничего не выключая.
    /// Личное не трогается: в наборах его нет. Возвращает, было ли «ровно выбранное».
    @discardableResult
    package func applyPresets(_ ids: Set<String>) -> Bool {
        let exact = defaults.bool(forKey: Self.presetsPendingKey)
        for feature in features where !feature.personal {
            let wanted = ids.contains(feature.id)
            if wanted || exact { apply(feature, wanted) }
        }
        defaults.removeObject(forKey: Self.presetsPendingKey)
        return exact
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
    /// - прежние выключатели, которых человек не трогал, записываются явно с умолчаниями версий до каталога
    ///   (`legacyDefaults`, замороженная копия), а не с нынешними `register`: смена умолчаний в этой или будущей версии
    ///   не меняет набор включённого у обновившихся. Ключа нет в `legacyDefaults` — берётся действующее значение.
    /// На чистой установке выключает прежние ключи функций с `freshDefault == false`, а если задан `freshPreset` — включает
    /// ровно его (рекомендуемый набор: окно первого запуска могут и закрыть, не выбрав). Возвращает записанные ключи
    /// (без записей набора).
    @discardableResult
    package func migrateIfNeeded(existingInstall: Bool, persistedKeys: Set<String>,
                                 legacyDefaults: [String: Bool] = [:], freshPreset: Set<String>? = nil) -> [String] {
        guard !defaults.bool(forKey: Self.migratedKey) else { return [] }
        defer { defaults.set(true, forKey: Self.migratedKey) }
        var written: [String] = []
        defer {
            if !existingInstall {
                defaults.set(true, forKey: Self.presetsPendingKey)
                if let freshPreset { applyPresets(freshPreset) }
                // Рекомендуемый набор — ещё не выбор человека: окно первого запуска может поставить ровно своё.
                defaults.set(true, forKey: Self.presetsPendingKey)
            }
        }
        for feature in features {
            if !existingInstall {
                guard !feature.ownsKey, !feature.freshDefault else { continue }
                for key in feature.keys where !persistedKeys.contains(key) {
                    defaults.set(false, forKey: key)
                    written.append(key)
                }
            } else if feature.ownsKey {
                guard !persistedKeys.contains(feature.keys[0]) else { continue }
                defaults.set(true, forKey: feature.keys[0])
                written.append(feature.keys[0])
            } else {
                for key in feature.keys where !persistedKeys.contains(key) {
                    defaults.set(legacyDefaults[key] ?? defaults.bool(forKey: key), forKey: key)
                    written.append(key)
                }
            }
        }
        return written
    }
}
