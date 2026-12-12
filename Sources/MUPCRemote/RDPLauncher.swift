import AppKit
import Foundation

/// Открыть `.rdp` в Windows App. Настоящий — `WindowsApp`; тесты подменяют, чтобы ничего не запускалось.
package protocol RDPOpening: Sendable {
    /// Windows App установлен.
    var isInstalled: Bool { get }
    /// Открыть файл в Windows App; false — не вышло.
    @MainActor func open(_ file: URL) -> Bool
}

/// Windows App (бывший Microsoft Remote Desktop): bundle id остался `com.microsoft.rdc.macos`.
package struct WindowsApp: RDPOpening {
    package static let bundleIDs = ["com.microsoft.rdc.macos", "com.microsoft.rdc.mac"]
    package init() {}

    private var appURL: URL? {
        Self.bundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }

    package var isInstalled: Bool { appURL != nil }
    /// Где установлен Windows App (для «Подключаться без окна Windows App» — его открывает приложение).
    package var applicationURL: URL? { appURL }

    @MainActor package func open(_ file: URL) -> Bool {
        guard let appURL else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([file], withApplicationAt: appURL, configuration: configuration)
        return true
    }
}

/// «Подключиться»: пишет `.rdp` в свою папку и открывает его в Windows App — только по нажатию человека
/// (кнопка, ⌃⌥⌘R, строка палитры). Файл остаётся: Windows App открывает его не сразу, а повторное нажатие перезапишет.
@MainActor
package struct RDPLauncher {
    package enum Outcome: Equatable, Sendable {
        case opened(URL)
        case noAddress
        case badAddress
        case noWindowsApp
        case writeFailed

        /// Что сказать человеку; nil — открыто.
        package var problem: String? {
            switch self {
            case .opened: return nil
            case .noAddress: return L("Адрес ПК неизвестен — свяжите ПК в «Windows-ПК»")
            case .badAddress: return L("Адрес ПК не подходит для RDP")
            case .noWindowsApp: return L("Нужен Windows App из App Store")
            case .writeFailed: return L("Не удалось записать файл подключения")
            }
        }
    }

    package let folder: URL
    package let opener: RDPOpening

    package init(folder: URL = RDPLauncher.standardFolder, opener: RDPOpening = WindowsApp()) {
        self.folder = folder
        self.opener = opener
    }

    /// `~/Library/Application Support/Mac Utils/RDP`.
    nonisolated package static var standardFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mac Utils/RDP", isDirectory: true)
    }

    package func connect(name: String, host: String?, preset: RDPPreset, suffix: String? = nil) -> Outcome {
        guard let host = host?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty else { return .noAddress }
        guard let text = RDPFile.text(host: host, preset: preset) else { return .badAddress }
        guard opener.isInstalled else { return .noWindowsApp }
        let url = folder.appendingPathComponent(RDPFile.fileName(for: name, suffix: suffix))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data(text.utf8).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            return .writeFailed
        }
        return opener.open(url) ? .opened(url) : .noWindowsApp
    }
}
