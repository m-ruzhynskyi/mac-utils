import CryptoKit
import Foundation

/// Запечатанная запись v2 (спецификация §8): «ML», 2, вид, seq (uint64 BE), шифротекст ‖ тег. Одна запись — одно двоичное
/// сообщение WebSocket. Каждому направлению и каждой фазе — свой ключ и счётчик с нуля.
package enum LinkV2Record {
    package enum Kind: UInt8, Sendable { case text = 1, chunk = 2 }
    package static let headerSize = 12
    package static let overhead = 28
    package static let maxText = 1 << 20
    package static let maxChunk = 28 + 256 * 1024
    /// После стольких записей ключ больше не используется: закрыть (1000) и подключиться заново.
    package static let seqLimit: UInt64 = 1 << 32

    static func limit(_ kind: Kind) -> Int { kind == .text ? maxText : maxChunk }

    static func header(_ kind: Kind, _ seq: UInt64) -> Data {
        var out = Data([0x4D, 0x4C, 2, kind.rawValue])
        withUnsafeBytes(of: seq.bigEndian) { out.append(contentsOf: $0) }
        return out
    }

    /// `iv XOR (00000000 ‖ seq)`, как в TLS 1.3.
    static func nonce(_ iv: Data, _ seq: UInt64) throws -> ChaChaPoly.Nonce {
        var n = [UInt8](iv)
        withUnsafeBytes(of: seq.bigEndian) { for (i, b) in $0.enumerated() { n[4 + i] ^= b } }
        return try ChaChaPoly.Nonce(data: n)
    }
}

/// Запечатывает исходящие записи одного направления.
package struct LinkV2Sealer: Sendable {
    private let key: LinkV2TrafficKey
    package private(set) var seq: UInt64

    /// `seq` ≠ 0 — только тесты.
    package init(_ key: LinkV2TrafficKey, seq: UInt64 = 0) { self.key = key; self.seq = seq }

    package var isExhausted: Bool { seq >= LinkV2Record.seqLimit }

    /// nil — текст длиннее предела или счётчик исчерпан.
    package mutating func seal(_ kind: LinkV2Record.Kind, _ plain: Data) -> Data? {
        guard !isExhausted, plain.count <= LinkV2Record.limit(kind) else { return nil }
        let header = LinkV2Record.header(kind, seq)
        guard let nonce = try? LinkV2Record.nonce(key.iv, seq),
              let box = try? ChaChaPoly.seal(plain, using: key.key, nonce: nonce, authenticating: header) else { return nil }
        seq += 1
        return header + box.ciphertext + box.tag
    }
}

/// Открывает входящие записи. Любая ошибка окончательна: после неё не открывается ничего.
package struct LinkV2Opener: Sendable {
    private let key: LinkV2TrafficKey
    package private(set) var seq: UInt64
    private var broken = false

    package init(_ key: LinkV2TrafficKey, seq: UInt64 = 0) { self.key = key; self.seq = seq }

    package mutating func open(_ record: Data) throws -> (kind: LinkV2Record.Kind, plain: Data) {
        do {
            guard !broken, seq < LinkV2Record.seqLimit, record.count >= LinkV2Record.overhead else { throw LinkV2.Failure.badRecord }
            let r = record.startIndex, body = r + LinkV2Record.headerSize, tag = record.endIndex - 16
            guard let kind = LinkV2Record.Kind(rawValue: record[r + 3]),
                  record.count - LinkV2Record.overhead <= LinkV2Record.limit(kind) else { throw LinkV2.Failure.badRecord }
            // Заголовок — ровно ожидаемый: «ML», 2 и следующий seq. Повтор, пропуск и перестановка не проходят.
            let header = LinkV2Record.header(kind, seq)
            guard record[r..<body] == header else { throw LinkV2.Failure.badRecord }
            let box = try ChaChaPoly.SealedBox(nonce: LinkV2Record.nonce(key.iv, seq), ciphertext: record[body..<tag], tag: record[tag...])
            let plain = try ChaChaPoly.open(box, using: key.key, authenticating: header)
            seq += 1
            return (kind, plain)
        } catch {
            broken = true
            throw LinkV2.Failure.badRecord
        }
    }
}
