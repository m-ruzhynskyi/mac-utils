import Foundation
import MUStreamCore

/// `~/Library/Application Support/MU Stream/`: власний ключ і сертифікати зв’язаних ПК. Права 0600, файли Moonlight не читаються.
public final class HostStore: @unchecked Sendable {
    public struct Host: Codable, Equatable, Sendable {
        public var certificate: String
        public var name: String
        /// З чим ми востаннє запускали програму на ПК (`LaunchPlan`).
        public var launched: LaunchedMode?
        /// Коли зв’язали (записи до цього поля — без дати).
        public var paired: Date?
    }

    private struct Contents: Codable { var identity: ClientIdentity?; var hosts: [String: Host] = [:] }

    private let file: URL
    private let lock = NSLock()
    private var contents: Contents

    public static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/MU Stream")
    }

    /// Файл зв’язування для повідомлень людині: `~/Library/Application Support/MU Stream/pairing.json`.
    public static var defaultFilePath: String {
        let path = defaultFolder.appending(path: "pairing.json").path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    public init(folder: URL = HostStore.defaultFolder) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Тека могла існувати раніше з ширшими правами, а в ній ключ.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        file = folder.appending(path: "pairing.json")
        // Зіпсований файл не стираємо мовчки: у ньому ключ, з яким зв’язані ПК.
        contents = FileManager.default.fileExists(atPath: file.path) ? try JSONDecoder().decode(Contents.self, from: Data(contentsOf: file)) : Contents()
    }

    public func identity() throws -> ClientIdentity {
        try lock.withLock {
            if let identity = contents.identity { return identity }
            guard let new = ClientIdentity.generate() else { throw StreamFailure.pairingRejected("не вдалося створити ключ") }
            contents.identity = new
            try save()
            return new
        }
    }

    private func key(_ address: HostAddress) -> String { address.host.lowercased() + ":\(address.port)" }

    public func host(_ address: HostAddress) -> Host? { lock.withLock { contents.hosts[key(address)] } }

    public func remember(_ address: HostAddress, certificate: String, name: String) throws {
        try lock.withLock {
            contents.hosts[key(address)] = Host(certificate: certificate, name: name, launched: nil, paired: Date())
            try save()
        }
    }

    public func setLaunched(_ address: HostAddress, _ mode: LaunchedMode?) throws {
        try lock.withLock {
            guard contents.hosts[key(address)] != nil, contents.hosts[key(address)]?.launched != mode else { return }
            contents.hosts[key(address)]?.launched = mode
            try save()
        }
    }

    /// Усі зв’язані ПК: адреса (як її вводять) і назва, яку повідомив ПК.
    public func paired() -> [SavedHosts.Paired] {
        lock.withLock {
            contents.hosts.keys.sorted().compactMap { key in
                guard let colon = key.lastIndex(of: ":"), let port = UInt16(key[key.index(after: colon)...]), let host = contents.hosts[key] else { return nil }
                var name = String(key[..<colon])
                if name.contains(":") { name = "[\(name)]" }
                if port != HostAddress.defaultPort { name += ":\(port)" }
                return SavedHosts.Paired(address: name, name: host.name)
            }
        }
    }

    public func forget(_ address: HostAddress) throws {
        try lock.withLock {
            contents.hosts[key(address)] = nil
            try save()
        }
    }

    private func save() throws {
        let temporary = file.appendingPathExtension("new")
        let data = try JSONEncoder().encode(contents)
        unlink(temporary.path)
        // Права одразу під час створення: жодної миті, коли ключ може прочитати хтось інший.
        let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard rename(temporary.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
