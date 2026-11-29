import Foundation

/// Настройки «Свет дома».
package enum PowerPrefs {
    package static let enabled = "power.enabled"
    package static let address = "power.address"
    package static let bar = "power.bar"
    package static let upsBlock = "power.upsBlock"
    package static let lost = "power.notify.lost"
    package static let back = "power.notify.back"
    package static let soon = "power.notify.soon"
    package static let soonMinutes = "power.notify.soonMinutes"
    package static let returnSoon = "power.notify.returnSoon"
    package static let schedule = "power.notify.schedule"
    package static let morning = "power.notify.morning"
    package static let silent = "power.notify.silent"
    package static let quiet = "power.notify.quiet"
    package static let memory = "power.noticeMemory"
    package static let cachedSchedule = "power.cachedSchedule"
    package static let upsLog = "power.upsLog"

    package static func bool(_ key: String, default value: Bool, in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) as? Bool ?? value
    }

    package static func notices(in defaults: UserDefaults) -> PowerNoticeSettings {
        var s = PowerNoticeSettings()
        s.lost = bool(lost, default: s.lost, in: defaults)
        s.back = bool(back, default: s.back, in: defaults)
        s.soon = bool(soon, default: s.soon, in: defaults)
        s.soonMinutes = defaults.object(forKey: soonMinutes) as? Int ?? s.soonMinutes
        s.returnSoon = bool(returnSoon, default: s.returnSoon, in: defaults)
        s.schedule = bool(schedule, default: s.schedule, in: defaults)
        s.morning = bool(morning, default: s.morning, in: defaults)
        s.silent = bool(silent, default: s.silent, in: defaults)
        s.quiet = bool(quiet, default: s.quiet, in: defaults)
        return s
    }

    package static func barMode(in defaults: UserDefaults) -> PowerBarMode {
        defaults.string(forKey: bar).flatMap(PowerBarMode.init) ?? .notable
    }
}

/// Где лежит токен доступа.
package protocol PowerTokenStore: Sendable {
    func load() -> String?
    /// Пустая строка — удалить.
    func save(_ token: String) throws
}

/// Файл в «Application Support/Mac Utils», доступ только у владельца (0600), как ключ трансляции и связь MU Link.
/// Связка ключей не подходит: у приложения с самоподписанным сертификатом macOS после каждого обновления снова
/// спрашивала бы пароль на элемент (см. `FileKeyStore` в MUScreenShare).
package struct PowerTokenFile: PowerTokenStore {
    package let url: URL

    package init(url: URL) { self.url = url }

    package static var standard: PowerTokenFile {
        PowerTokenFile(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mac Utils", isDirectory: true).appendingPathComponent("power-bot.token"))
    }

    package func load() -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    package func save(_ token: String) throws {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = FileManager.default
        if value.isEmpty {
            if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
            return
        }
        // Перевод строки в токене подменил бы заголовки запроса.
        guard value.allSatisfy({ $0.isASCII && !$0.isWhitespace && !$0.isNewline }) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        let folder = url.deletingLastPathComponent()
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temp = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard files.createFile(atPath: temp.path, contents: Data(value.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            _ = try files.replaceItemAt(url, withItemAt: temp)
        } catch {
            try? files.removeItem(at: temp)
            throw error
        }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
