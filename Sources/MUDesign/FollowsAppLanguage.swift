import SwiftUI
import MUL10n

package extension View {
    /// Корень окна на языке интерфейса: при смене языка содержимое пересоздаётся (`.id`) и берёт строки заново;
    /// даты и числа — по языку (`\.locale`). Состояние, которое должно пережить смену
    /// (выбранный раздел, плашки), держите снаружи — в моделях или в представлении выше.
    func followsAppLanguage() -> some View { modifier(FollowsAppLanguage()) }
}

private struct FollowsAppLanguage: ViewModifier {
    @ObservedObject private var language = LanguageModel.shared

    func body(content: Content) -> some View {
        content.id(language.current).environment(\.locale, language.current.locale)
    }
}
