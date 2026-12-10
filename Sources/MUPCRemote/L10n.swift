import Foundation
import MUL10n

/// Строка интерфейса на выбранном языке. Ключ — русский текст, переводы — `Localizable.xcstrings` этого модуля
/// (`scripts/l10n.py sync MUPCRemote`, docs/l10n-glossary.md); `args` — значения для `%@` / `%lld`.
func L(_ key: String, _ args: CVarArg...) -> String {
    MUL10n.text(key, bundle: "MacUtils_MUPCRemote", args: args)
}
