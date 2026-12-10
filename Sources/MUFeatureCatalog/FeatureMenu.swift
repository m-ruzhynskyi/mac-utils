import Foundation
import MUDesign

/// Меню значка 🔧: только включённое, вверху «★ Избранное», ниже — по категориям каталога.
/// Пункты знает приложение (`Entry` — что угодно); здесь только правила, какие пункты где.
package enum FeatureMenu {
    package static var favoritesTitle: String { L("★ Избранное") }

    package struct Section<Entry> {
        /// `nil` у категории не бывает; у избранного — `favoritesTitle`.
        package let title: String
        package let isFavorites: Bool
        package let entries: [Entry]
    }

    /// `feature` — функция пункта (`id`), `primary` — главный пункт функции (он и попадает в избранное).
    /// Главный пункт избранной функции показывается только в избранном, остальные её пункты — в категории.
    package static func plan<Entry>(_ entries: [Entry], catalog: FeatureCatalog, favorites: [String],
                                    feature: (Entry) -> String, primary: (Entry) -> Bool) -> [Section<Entry>] {
        let on = entries.indices.filter { catalog.feature(feature(entries[$0])).map(catalog.isOn) ?? false }
        var used = Set<Int>()
        var favoriteEntries: [Entry] = []
        for id in favorites {
            guard let index = on.first(where: { !used.contains($0) && feature(entries[$0]) == id && primary(entries[$0]) }) else { continue }
            used.insert(index)
            favoriteEntries.append(entries[index])
        }
        var sections: [Section<Entry>] = []
        if !favoriteEntries.isEmpty { sections.append(Section(title: favoritesTitle, isFavorites: true, entries: favoriteEntries)) }
        for group in SettingsGroup.allCases {
            let list = on.filter { !used.contains($0) && catalog.feature(feature(entries[$0]))?.category == group }.map { entries[$0] }
            if !list.isEmpty { sections.append(Section(title: group.title, isFavorites: false, entries: list)) }
        }
        return sections
    }
}

/// Избранные функции (их главный пункт — вверху меню 🔧). Пока человек ничего не отмечал — `defaultIDs`.
package extension FeatureCatalog {
    static let favoritesKey = "featureCatalog.favorites"

    func favorites(default defaultIDs: [String]) -> [String] {
        defaults.stringArray(forKey: Self.favoritesKey) ?? defaultIDs
    }

    func isFavorite(_ id: String, default defaultIDs: [String]) -> Bool {
        favorites(default: defaultIDs).contains(id)
    }

    /// Новая избранная — в конец списка.
    func setFavorite(_ id: String, _ on: Bool, default defaultIDs: [String]) {
        var list = favorites(default: defaultIDs).filter { $0 != id }
        if on { list.append(id) }
        defaults.set(list, forKey: Self.favoritesKey)
    }
}
