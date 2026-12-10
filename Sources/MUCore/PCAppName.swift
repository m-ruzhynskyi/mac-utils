import Foundation

/// Как называется приложение на связанном Windows-ПК — для текстов Mac («… на ПК не отвечает», «обновите …»).
/// Имя приходит от самого ПК: `hello.app` и `status.app` протокола MU Link (MULink запоминает его после проверки подписи,
/// на `ready`). До первой связи и после перезапуска Mac Utils — запасное «MU Station» (так ПК-приложение называется с 1.4;
/// старый ПК пришлёт своё «Mac Utils Share»). Протокол не меняется: поле `app` было всегда, Mac его только показывает.
public enum PCAppName {
    /// Имя Windows-приложения сейчас: им называют и ссылку «скачать для Windows».
    public static let fallback = "MU Station"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: String?

    /// Имя для текстов: от ПК, иначе «MU Station».
    public static var current: String { lock.withLock { stored } ?? fallback }

    /// Имя от ПК (`hello.app`, `status.app`). Пустое или странное (управляющие символы, длиннее 40) — не меняет прежнего.
    public static func update(_ app: String) {
        let name = app.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 40, !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return }
        lock.withLock { stored = name }
    }

    /// Забыть имя от ПК (тесты; ПК развязан).
    public static func reset() { lock.withLock { stored = nil } }
}
