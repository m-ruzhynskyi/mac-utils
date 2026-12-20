import Foundation
import MUStreamCore

/// `~/Library/Application Support/MU Stream/`: власний ключ і сертифікати зв’язаних ПК. Права 0600, файли Moonlight не читаються.
public final class HostStore: @unchecked Sendable {
    public struct Host: Codable, Equatable, Sendable {
        public var certificate: String
        public var name: String
    }

    private struct Contents: Codable { var identity: ClientIdentity?; var hosts: [String: Host] = [:] }

    private let file: URL
    private let lock = NSLock()
    private var contents: Contents

    public static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/MU Stream")
    }

    public init(folder: URL = HostStore.defaultFolder) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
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
            contents.hosts[key(address)] = Host(certificate: certificate, name: name)
            try save()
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
        try? FileManager.default.removeItem(at: temporary)
        guard FileManager.default.createFile(atPath: temporary.path, contents: try JSONEncoder().encode(contents), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        _ = try FileManager.default.replaceItemAt(file, withItemAt: temporary)
    }
}
