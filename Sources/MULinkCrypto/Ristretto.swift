import Clibsodium
import Foundation

/// Группа ristretto255 (RFC 9496) из libsodium — ровно то, чего нет в CryptoKit и что нужно CPace. Своей арифметики здесь нет.
package enum Ristretto255 {
    package static let pointSize = 32
    package static let scalarSize = 32
    package static let hashSize = 64

    /// `sodium_init` — один раз: выбирает реализации под процессор и источник случайности. Повторный вызов безвреден.
    private static let ready: Bool = sodium_init() >= 0

    /// «Байты → точка», RFC 9496 §4.3.4 (НЕ hash-to-curve из RFC 9380).
    package static func point(fromHash hash: Data) -> Data? {
        guard ready, hash.count == hashSize, hash.count == crypto_core_ristretto255_hashbytes() else { return nil }
        var out = [UInt8](repeating: 0, count: pointSize)
        guard crypto_core_ristretto255_from_hash(&out, [UInt8](hash)) == 0 else { return nil }
        return Data(out)
    }

    /// Равномерный скаляр 1…L−1.
    package static func randomScalar() -> Data? {
        guard ready else { return nil }
        var out = [UInt8](repeating: 0, count: scalarSize)
        crypto_core_ristretto255_scalar_random(&out)
        return Data(out)
    }

    /// `scalar · point`. nil — точка закодирована неканонически или результат — нейтральный элемент: протокол обязан прерваться.
    package static func multiply(_ scalar: Data, _ point: Data) -> Data? {
        guard ready, scalar.count == scalarSize, point.count == pointSize else { return nil }
        var out = [UInt8](repeating: 0, count: pointSize)
        guard crypto_scalarmult_ristretto255(&out, [UInt8](scalar), [UInt8](point)) == 0 else { return nil }
        return Data(out)
    }

    package static func isValid(_ point: Data) -> Bool {
        guard ready, point.count == pointSize else { return false }
        return crypto_core_ristretto255_is_valid_point([UInt8](point)) == 1
    }
}
