import Foundation
import MUL10n

/// Строка интерфейса на выбранном языке. Ключ — русский текст, переводы — `Localizable.xcstrings` этого модуля
/// (`scripts/l10n.py sync MURemoteConnections`, docs/l10n-glossary.md); `args` — значения для `%@` / `%lld`.
func L(_ key: String, _ args: CVarArg...) -> String {
    MUL10n.text(key, bundle: "MacUtils_MURemoteConnections", args: args)
}

/// Ключ, который переводится позже, при показе (`LT`): для строк в данных, созданных один раз (`static let`,
/// описания функций, наборы), — так они меняют язык на лету. Возвращает сам ключ.
func LK(_ key: String) -> String { key }

/// Перевод ключа, сохранённого через `LK("…")`.
func LT(_ key: String) -> String {
    MUL10n.text(key, bundle: "MacUtils_MURemoteConnections")
}
