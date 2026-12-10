import Foundation

/// Набор первого запуска («Что вам нужно?»): несколько функций для одного случая. Наборы сочетаются.
/// Личного (`FeatureDescriptor.personal`) в наборах нет: оно только в каталоге.
package struct FeaturePreset: Identifiable, Sendable {
    package let id: String
    /// Русский текст — ключ перевода (`LK("…")`); на экран — `title`.
    package let titleKey: String
    package var title: String { FeatureText.localize(titleKey) }
    package let featureIDs: [String]
    /// Отмечен заранее («Рекомендуем»).
    package let recommended: Bool

    package init(id: String, title: String, featureIDs: [String], recommended: Bool = false) {
        self.id = id; self.titleKey = title; self.featureIDs = featureIDs; self.recommended = recommended
    }
}
