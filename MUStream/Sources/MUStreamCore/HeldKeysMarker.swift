import Foundation

/// Позначка «MU Stream тримає вимкненими сполучення macOS»: номери з `com.apple.symbolichotkeys`.
/// Пишеться до вимкнення, стирається після повернення. Лишилася після виходу — процес упав або його вбили:
/// тоді `MUStream --restore-keys` (запускає Mac Utils або наступний запуск) повертає саме їх.
public enum HeldKeysMarker {
    /// Окрема MU Stream.
    public static let fileName = "held-keys.json"
    /// MU Stream під Mac Utils (`--control`); цю позначку перевіряє Mac Utils після виходу процесу.
    public static let macUtilsFileName = "held-keys-mac-utils.json"

    public static func read(_ url: URL) -> [Int] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Int].self, from: $0) } ?? []
    }

    /// Порожньо — файлу немає.
    public static func write(_ ids: [Int], to url: URL) {
        guard !ids.isEmpty else { try? FileManager.default.removeItem(at: url); return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(ids).write(to: url, options: .atomic)
    }
}
