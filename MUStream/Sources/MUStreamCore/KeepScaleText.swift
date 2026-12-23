import Foundation

/// Назва перемикача трьома мовами. Решта текстів MU Stream поки лише українською; мова — системна.
public enum KeepScaleText {
    public static func title(_ languages: [String] = Locale.preferredLanguages) -> String {
        let titles = ["uk": "Не змінювати масштаб Mac", "ru": "Не менять масштаб Mac", "en": "Keep Mac scale"]
        return languages.lazy.compactMap { titles[String($0.prefix(2))] }.first ?? titles["uk"]!
    }
}
