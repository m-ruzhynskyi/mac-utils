import CryptoKit
import Foundation

/// MU Link, протокол версии 2: метки, журнал и вывод ключей. Описание — `docs/mu-link-protocol.md`, «Версия 2».
/// Здесь только склейка CryptoKit и CPace по спецификации; JSON и сеть — в `MULink`.
package enum LinkV2 {
    package static let version = 2

    /// Причина обрыва: код ошибки протокола и код закрытия WebSocket.
    package struct Failure: Error, Equatable, Sendable {
        package let code: String
        package let close: UInt16
        package init(code: String, close: UInt16) { self.code = code; self.close = close }

        package static let badRecord = Failure(code: "bad-record", close: 4400)
        package static let badHandshake = Failure(code: "bad-handshake", close: 4401)
        package static let badSignature = Failure(code: "bad-signature", close: 4401)
        package static let badCode = Failure(code: "bad-code", close: 4403)
        package static let downgrade = Failure(code: "downgrade", close: 4426)
        package static let updateRequired = Failure(code: "update-required", close: 4426)
    }

    // MARK: откат

    /// «MUL2DNGR»: новый ПК, отвечая по v1, ставит эти байты в конец подписанного `serverNonce` (как TLS 1.3, RFC 8446 §4.1.3).
    package static let downgradeMarker = Data("MUL2DNGR".utf8)

    package static func hasDowngradeMarker(_ nonce: Data) -> Bool { nonce.count == 32 && nonce.suffix(8) == downgradeMarker }

    // MARK: подписи

    package static let pcAuthLabel = "mu-link/2 pc-auth"
    package static let macAuthLabel = "mu-link/2 mac-auth"
    package static let keyUpdateLabel = "mu-link/2 key-update"

    static func labelled(_ label: String, _ body: Data) -> Data { Data(label.utf8) + [0] + body }

    /// Что подписывает сторона в `pc-auth` / `mac-auth`: метка ‖ 00 ‖ TH.
    package static func authInput(_ label: String, th: Data) -> Data { labelled(label, th) }

    /// Можно ли ключу устройства Mac подписать эти байты: только `mac-auth` и ровно 32 байта TH.
    package static func isMacAuthInput(_ message: Data) -> Bool {
        let prefix = labelled(macAuthLabel, Data())
        return message.count == prefix.count + 32 && message.prefix(prefix.count) == prefix
    }

    /// Всё, что вообще подписывают ключи MU Link v2: `pc-auth` и `mac-auth` — 32 байта после метки, `key-update` — 96.
    package static func isSigningInput(_ message: Data) -> Bool {
        [(pcAuthLabel, 32), (macAuthLabel, 32), (keyUpdateLabel, 96)].contains { label, size in
            let prefix = labelled(label, Data())
            return message.count == prefix.count + size && message.starts(with: prefix)
        }
    }

    /// `key-update` (§10): новый ключ подписывает TH_m этого сеанса и оба публичных ключа.
    package static func keyUpdateInput(thM: Data, oldPub: Data, newPub: Data) -> Data { labelled(keyUpdateLabel, thM + oldPub + newPub) }

    package static func verify(pub: Data, sig: Data, message: Data) -> Bool {
        guard pub.count == 32, sig.count == 64, let key = try? Curve25519.Signing.PublicKey(rawRepresentation: pub) else { return false }
        return key.isValidSignature(sig, for: message)
    }

    static func hmac(_ key: SymmetricKey, _ message: Data) -> Data { Data(HMAC<SHA256>.authenticationCode(for: message, using: key)) }

    /// Сравнение за постоянное время (внутри CryptoKit).
    static func hmacMatches(_ mac: Data, _ key: SymmetricKey, _ message: Data) -> Bool {
        mac.count == 32 && HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: message, using: key)
    }
}

/// Журнал рукопожатия: точные байты каждого сообщения с длиной впереди.
package struct LinkV2Transcript: Sendable {
    private var hash = SHA256()
    package init() { hash.update(data: LinkV2.labelled("mu-link/2 transcript", Data())) }

    /// Добавить сообщение; возвращает TH после него.
    package mutating func add(_ message: Data) -> Data {
        withUnsafeBytes(of: UInt32(message.count).bigEndian) { hash.update(bufferPointer: $0) }
        hash.update(data: message)
        return Data(hash.finalize())
    }
}

/// Ключ и IV одного направления.
package struct LinkV2TrafficKey: Sendable, Equatable {
    package let key: SymmetricKey
    package let iv: Data
}

/// Ключи обоих направлений одной фазы (hs или ap).
package struct LinkV2Keys: Sendable {
    package let macToPC: LinkV2TrafficKey
    package let pcToMac: LinkV2TrafficKey
}

/// Рукопожатие v2 без сети и JSON — одинаковое для обеих сторон (Mac и двойник ПК). Вызывающий отвечает за порядок сообщений
/// и передаёт сюда их точные байты.
package struct LinkV2Handshake: Sendable {
    package let macPub: Data
    package let pcPub: Data
    private var transcript = LinkV2Transcript()
    private let prk: SymmetricKey
    package let thHello: Data
    /// TH_pc, TH_a, TH_b, TH_m — появляются по мере сообщений.
    package private(set) var thPC: Data?
    package private(set) var thA: Data?
    package private(set) var thB: Data?
    package private(set) var thM: Data?
    /// Ключи подтверждения кода (`ck_pc`, `ck_mac`), Yb — только при сопряжении.
    private var pake: (pc: SymmetricKey, mac: SymmetricKey, yb: Data)?

    /// `ownKx` — одноразовый ключ; после вывода ключей вызывающий его больше не держит.
    package init(ownKx: Curve25519.KeyAgreement.PrivateKey, peerKx: Data, macPub: Data, pcPub: Data,
                 macHello: Data, pcHello: Data) throws {
        guard macPub.count == 32, pcPub.count == 32, macPub != pcPub, peerKx.count == 32,
              peerKx != ownKx.publicKey.rawRepresentation,
              let peer = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerKx),
              let secret = try? ownKx.sharedSecretFromKeyAgreement(with: peer) else { throw LinkV2.Failure.badHandshake }
        // Точка малого порядка: dh из нулей не секрет.
        guard secret.withUnsafeBytes({ $0.reduce(UInt8(0)) { $0 | $1 } }) != 0 else { throw LinkV2.Failure.badHandshake }
        self.macPub = macPub; self.pcPub = pcPub
        prk = SymmetricKey(data: secret.withUnsafeBytes {
            HKDF<SHA256>.extract(inputKeyMaterial: SymmetricKey(data: $0), salt: Data("mu-link/2 hs".utf8))
        })
        _ = transcript.add(macHello)
        thHello = transcript.add(pcHello)
    }

    /// `E(label, TH, L)` спецификации.
    private func expand(_ label: String, _ th: Data, _ count: Int) -> SymmetricKey {
        HKDF<SHA256>.expand(pseudoRandomKey: prk, info: LinkV2.labelled(label, th), outputByteCount: count)
    }

    private func keys(_ phase: String, _ th: Data) -> LinkV2Keys {
        func one(_ direction: String) -> LinkV2TrafficKey {
            LinkV2TrafficKey(key: expand("mu-link/2 \(phase) key \(direction)", th, 32),
                             iv: expand("mu-link/2 \(phase) iv \(direction)", th, 12).withUnsafeBytes { Data($0) })
        }
        return LinkV2Keys(macToPC: one("mac>pc"), pcToMac: one("pc>mac"))
    }

    package var handshakeKeys: LinkV2Keys { keys("hs", thHello) }
    /// Ключи сеанса — после `mac-auth`.
    package var applicationKeys: LinkV2Keys? { thM.map { keys("ap", $0) } }

    // MARK: pc-auth

    package var pcAuthInput: Data { LinkV2.authInput(LinkV2.pcAuthLabel, th: thHello) }
    package func pcFin(sig: Data) -> Data { LinkV2.hmac(expand("mu-link/2 fin pc", thHello, 32), thHello + sig) }

    /// Mac: сначала `fin`, потом подпись; `message` — байты `pc-auth`.
    package mutating func receivePCAuth(_ message: Data, sig: Data, fin: Data) throws {
        guard LinkV2.hmacMatches(fin, expand("mu-link/2 fin pc", thHello, 32), thHello + sig),
              LinkV2.verify(pub: pcPub, sig: sig, message: pcAuthInput) else { throw LinkV2.Failure.badSignature }
        addPCAuth(message)
    }

    package mutating func addPCAuth(_ message: Data) { thPC = transcript.add(message) }

    // MARK: сопряжение

    private static let adMac = Data("mac".utf8), adPC = Data("pc".utf8)

    /// Доля CPace для кода: `sid` = TH_pc, поэтому в другом канале генератор другой. `scalar` — только векторы.
    package func pakeShare(code: String, scalar: Data? = nil) -> CPace.Share? {
        guard let thPC else { return nil }
        return CPace.Share(prs: Data(code.utf8), ci: CPace.lvCat(Data("mu-link/2 pair".utf8), macPub, pcPub), sid: thPC, scalar: scalar)
    }

    package mutating func addPakeA(_ message: Data) { thA = transcript.add(message) }

    /// Общий ключ кода: `own` — своя доля, `ya`/`yb` — точки из сообщений. Бросает `bad-handshake` на неверной точке.
    package mutating func derivePake(own: CPace.Share, peer: Data, ya: Data, yb: Data) throws {
        guard let thPC, let thA, let k = own.secret(with: peer) else { throw LinkV2.Failure.badHandshake }
        let isk = CPace.isk(sid: thPC, k: k, ya: ya, ada: Self.adMac, yb: yb, adb: Self.adPC)
        let prkP = SymmetricKey(data: HKDF<SHA256>.extract(inputKeyMaterial: SymmetricKey(data: isk), salt: Data("mu-link/2 pake".utf8)))
        func ck(_ label: String) -> SymmetricKey {
            HKDF<SHA256>.expand(pseudoRandomKey: prkP, info: LinkV2.labelled(label, thA), outputByteCount: 32)
        }
        pake = (ck("mu-link/2 pake pc"), ck("mu-link/2 pake mac"), yb)
    }

    /// `tag_pc = HMAC(ck_pc, TH_a ‖ Yb)`.
    package var pcTag: Data? {
        guard let pake, let thA else { return nil }
        return LinkV2.hmac(pake.pc, thA + pake.yb)
    }

    package func checkPCTag(_ tag: Data) -> Bool {
        guard let pake, let thA else { return false }
        return LinkV2.hmacMatches(tag, pake.pc, thA + pake.yb)
    }

    package mutating func addPakeB(_ message: Data) { thB = transcript.add(message) }

    /// `tag_mac = HMAC(ck_mac, TH_b)`.
    package var macTag: Data? {
        guard let pake, let thB else { return nil }
        return LinkV2.hmac(pake.mac, thB)
    }

    package func checkMacTag(_ tag: Data) -> Bool {
        guard let pake, let thB else { return false }
        return LinkV2.hmacMatches(tag, pake.mac, thB)
    }

    // MARK: mac-auth

    /// TH_x: TH_b при сопряжении, иначе TH_pc.
    private var thX: Data? { thB ?? thPC }
    package var macAuthInput: Data? { thX.map { LinkV2.authInput(LinkV2.macAuthLabel, th: $0) } }
    package func macFin(sig: Data) -> Data? { thX.map { LinkV2.hmac(expand("mu-link/2 fin mac", thHello, 32), $0 + sig) } }

    /// ПК: сначала `fin`, потом подпись. Есть ли ключ в списке — решает вызывающий, и только после этого (F8).
    package mutating func receiveMacAuth(_ message: Data, sig: Data, fin: Data) throws {
        guard let thX, let input = macAuthInput, LinkV2.hmacMatches(fin, expand("mu-link/2 fin mac", thHello, 32), thX + sig),
              LinkV2.verify(pub: macPub, sig: sig, message: input) else { throw LinkV2.Failure.badSignature }
        addMacAuth(message)
    }

    package mutating func addMacAuth(_ message: Data) { thM = transcript.add(message) }
}
