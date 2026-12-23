import CryptoKit
import Foundation

/// CPace, набор `CPACE-RISTR255-SHA512`, режим «инициатор-ответчик» — строго по draft-irtf-cfrg-cpace-21.
/// Имена функций — как в черновике; правильность подтверждают его векторы (приложения A и B.3).
package enum CPace {
    package static let dsi = Data("CPaceRistretto255".utf8)
    package static let dsiISK = Data("CPaceRistretto255_ISK".utf8)
    /// Размер блока SHA-512 (`H.s_in_bytes`).
    package static let hashBlock = 128

    /// Длина в LEB128, затем данные (A.1.1).
    package static func prependLen(_ data: Data) -> Data {
        var out = Data(), length = data.count
        repeat {
            let low = UInt8(length & 0x7F)
            length >>= 7
            out.append(length == 0 ? low : low | 0x80)
        } while length != 0
        return out + data
    }

    package static func lvCat(_ parts: Data...) -> Data { parts.reduce(into: Data()) { $0.append(prependLen($1)) } }

    /// A.2: DSI и PRS с нулями занимают первый блок хеша целиком.
    package static func generatorString(prs: Data, ci: Data, sid: Data) -> Data {
        let pad = max(0, hashBlock - 1 - prependLen(prs).count - prependLen(dsi).count)
        return lvCat(dsi, prs, Data(count: pad), ci, sid)
    }

    package static func calculateGenerator(prs: Data, ci: Data, sid: Data) -> Data? {
        Ristretto255.point(fromHash: Data(SHA512.hash(data: generatorString(prs: prs, ci: ci, sid: sid))))
    }

    package static func transcriptIR(_ ya: Data, _ ada: Data, _ yb: Data, _ adb: Data) -> Data { lvCat(ya, ada) + lvCat(yb, adb) }

    package static func isk(sid: Data, k: Data, ya: Data, ada: Data, yb: Data, adb: Data) -> Data {
        Data(SHA512.hash(data: lvCat(dsiISK, sid, k) + transcriptIR(ya, ada, yb, adb)))
    }

    /// Одна сторона одного обмена: одноразовый скаляр и своя точка.
    package struct Share: Sendable {
        /// Своё `Y`, 32 байта.
        package let point: Data
        private let scalar: Data

        /// `scalar` задают только тесты с векторами.
        package init?(prs: Data, ci: Data, sid: Data, scalar fixed: Data? = nil) {
            guard let generator = CPace.calculateGenerator(prs: prs, ci: ci, sid: sid),
                  let scalar = fixed ?? Ristretto255.randomScalar(),
                  let point = Ristretto255.multiply(scalar, generator) else { return nil }
            self.scalar = scalar; self.point = point
        }

        /// `scalar_mult_vfy`: nil — чужая точка неверна или K нейтрален.
        package func secret(with peer: Data) -> Data? { Ristretto255.multiply(scalar, peer) }
    }
}
