import CryptoKit
import Foundation
import MULinkCrypto

/// Отдельный ключ MU Link этого Mac (аудит F12): «Сменить ID» трансляции и утечка её ключа не касаются пары с ПК.
/// Создаётся при первой надобности. Хранение даёт приложение: файл 0600, как у ключа трансляции.
package final class LinkIdentity: @unchecked Sendable {
    private let load: () throws -> Data?
    private let save: (Data) throws -> Void
    private let log: (String) -> Void
    private let lock = NSLock()
    private var cached: LinkKey?

    package init(load: @escaping () throws -> Data?, save: @escaping (Data) throws -> Void, log: @escaping (String) -> Void = { _ in }) {
        self.load = load; self.save = save; self.log = log
    }

    /// nil — ключ не прочитать или не записать: такой ключ ПК показывать нельзя, пара сломалась бы после перезапуска.
    package var signer: LinkSigner? {
        lock.withLock {
            if let cached { return cached }
            do {
                if let data = try load() {
                    // Испорченный файл не перезаписываем: ПК, возможно, знает именно этот ключ.
                    guard let key = LinkKey(seed: data) else { log("ключ MU Link испорчен (\(data.count) байт)"); return nil }
                    cached = key
                    return key
                }
                let seed = Curve25519.Signing.PrivateKey().rawRepresentation
                try save(seed)
                cached = LinkKey(seed: seed)
                return cached
            } catch {
                log("ключ MU Link недоступен: \(error)")
                return nil
            }
        }
    }

    /// Ключ в памяти: тесты и самопроверка.
    package static func memory() -> LinkIdentity {
        let box = SeedBox()
        return LinkIdentity(load: { box.seed }, save: { box.seed = $0 })
    }

    private final class SeedBox: @unchecked Sendable { var seed: Data? }
}
