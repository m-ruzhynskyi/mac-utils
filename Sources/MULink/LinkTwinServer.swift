import CryptoKit
import Foundation
import MULinkCrypto
import Network

/// Сторона ПК по `docs/mu-link-protocol.md` без сети: сопряжение кодом, проверка подписи Mac, пульс и `status`.
/// Повторяет логику `windows/link/server.js`; используется двойником ПК в самопроверке и тестах.
package final class LinkPCCore: @unchecked Sendable {
    package let key: LinkSigner
    package var name: String
    package var version: String
    /// Связанные Mac: публичный ключ → имя.
    package private(set) var knownMacs: [String: String] = [:]
    /// 1 — старая MU Station: `kx` не знает, отвечает и связывает по v1.
    package var speaks = LinkV2.version
    /// «Пускать старые Mac (без защиты сеанса)».
    package var allowsLegacy = true
    /// Пары, говорившие по v2: на v1 с ними ПК не соглашается.
    package private(set) var v2Macs: Set<String> = []
    /// Предел попыток с одного адреса (у двойника адрес один — петля), аудит F10.
    package var maxAttemptsPerAddress = 2
    /// Тесты: что ответит ПК на `key-update`; `dropsKeyUpdateAck` — записал смену, но оборвал связь до ответа (один раз).
    package var keyUpdateError: String?
    package var dropsKeyUpdateAck = false
    package private(set) var keyUpdates = 0
    /// Тесты: чужой узел на месте ПК — вместо `pc-auth` запечатанный (hs) `error` с этим кодом.
    package var errorBeforeAuth: String?
    private var pairingBusy = false
    private var pairingCode: String?
    private var pairingExpires = Date.distantPast
    private var attempts = 0
    private let lock = NSLock()
    /// Сколько раз ПК «заблокировал Windows» (двойник ничего не блокирует, только считает).
    package private(set) var lockCount = 0
    /// Тесты: что ответит ПК на `lock` (nil — успех).
    package var lockError: String?

    package static let pairingLifetime: TimeInterval = 120
    package static let maxAttempts = 5
    package static let defaultCaps = [LinkWire.Cap.lock, LinkWire.Cap.clipImage, LinkWire.Cap.files,
                                      LinkWire.Cap.clipText, LinkWire.Cap.openURL]
    /// Ссылки, «открытые» на ПК (двойник браузер не запускает), и ответ на них в тестах.
    package private(set) var openedURLs: [String] = []
    package var openURLError: String?
    /// Тесты: питание, которое двойник отдаёт в `status`.
    package var power = LinkPower()
    /// Общий буфер (§6.4): последний `clip-sync` от Mac, тексты с Mac, ответы Mac на тексты и картинки с ПК.
    package private(set) var clipSync: (on: Bool, secrets: Bool)?
    package private(set) var clipTexts: [String] = []
    package private(set) var macAcks: [String: String?] = [:]
    /// Тесты: что ответит ПК на текст (nil — положил в буфер).
    package var clipTextError: String?
    /// Чужой узел на месте ПК (тесты аудита F15): на `pair` — ошибка с этим кодом и своим текстом.
    package var pairRefusal: (code: String, message: String)?
    /// Что умеет двойник (тесты: ПК без `clip-image` или `files` — старый Share).
    package var caps = LinkPCCore.defaultCaps
    /// Файлы «на Рабочем столе\С Mac» двойника: имя (путь в пакете) → байты.
    package var receivedFiles: [String: Data] { lock.withLock { files } }
    private var files: [String: Data] = [:]
    /// Недокачанное: «sha256-size» → байты (как `.mu-part` на ПК; переживает переподключение).
    package var partialFiles: [String: Data] { lock.withLock { partials } }
    private var partials: [String: Data] = [:]
    /// Тесты: свободное место на «диске» двойника.
    package var freeSpace = Int.max
    /// Тесты: не подтверждать записанное (`file-ack`) — Mac встаёт, отправив окно 16 МиБ.
    package var holdFileAcks = false
    /// Сколько раз Mac предлагал файл (повтор после обрыва +1) и с какого байта последний раз приняли.
    package private(set) var fileOffers = 0
    package private(set) var lastAcceptOffset = 0
    /// Картинка, положенная «в буфер ПК» последней (двойник буфера не трогает), и сколько их было.
    package private(set) var clipboardImage: Data?
    package private(set) var clipCount = 0
    /// Сколько передач `clip-image` началось (каждый повтор после обрыва +1).
    package var clipStarts: Int { lock.withLock { starts } }
    private var starts = 0
    /// Тесты: что ответит ПК на запись в буфер (nil — успех).
    package var clipError: String?
    /// Тесты: не отвечать на картинку (Mac должен дождаться 10 с и сказать «не подтвердил»).
    package var ignoresClip = false
    /// §7.2 «Папка под курсором» (с `files-drop` в `caps`): что под курсором сейчас.
    package var dropTarget = LinkDropTarget(kind: .folder, folder: "Отчёты")
    /// Тесты (§7.3): ПК отдаёт куски файла на Mac только до этого байта (дальше — «обрыв»).
    package var stopOutgoingAt: Int?
    /// Тесты: не отвечать на `file-target` (Mac должен обойтись без ответа).
    package var ignoresTarget = false
    /// Запросы `file-target`: `batch` (nil — проба).
    package var targetRequests: [String?] { lock.withLock { targets } }
    private var targets: [String?] = []
    /// Папки пакетов, запомненные по `file-target` с `batch`.
    private var batchTargets: [String: LinkDropTarget] = [:]
    /// `caps` из hello Mac (§7.3: `files-in`).
    package internal(set) var macCaps: [String] {
        get { lock.withLock { macCapsValue } }
        set { lock.withLock { macCapsValue = newValue } }
    }
    private var macCapsValue: [String] = []
    /// Ответы Mac на файлы ПК → Mac (§7.3): `file-accept`, `file-ack`, `file-done`, `file-cancel` по порядку.
    package var macFileReplies: [LinkMessage] { lock.withLock { macReplies } }
    private var macReplies: [LinkMessage] = []

    package init(key: LinkSigner, name: String, version: String) { self.key = key; self.name = name; self.version = version }

    /// «Связать с Mac»: новый код на 2 минуты.
    package func openPairing(now: Date = Date(), code: String = LinkCrypto.newCode()) -> String {
        lock.withLock {
            pairingCode = code; pairingExpires = now.addingTimeInterval(Self.pairingLifetime); attempts = 0; pairingBusy = false
            return code
        }
    }

    /// Окно сопряжения открыто и код ещё действует.
    package var pairingOpen: Bool { lock.withLock { pairingCode != nil && Date() < pairingExpires } }

    /// v2: `pake-a` пришёл — потратить попытку и отдать код. Попытка тратится здесь, а не по итогу: иначе обрыв после
    /// `pake-b` был бы бесплатной догадкой.
    package func beginPake(now: Date = Date()) -> Result<(code: String, attemptsLeft: Int), LinkV2.Failure> {
        func refuse(_ code: String) -> Result<(code: String, attemptsLeft: Int), LinkV2.Failure> { .failure(.init(code: code, close: LinkWire.Close.pairing)) }
        return lock.withLock {
            guard let code = pairingCode, now < pairingExpires else { pairingCode = nil; return refuse(attempts >= Self.maxAttempts ? "code-burned" : "pairing-closed") }
            guard !pairingBusy else { return refuse("busy") }
            guard attempts < maxAttemptsPerAddress else { return refuse("rate-limited") }
            attempts += 1
            if attempts >= Self.maxAttempts { pairingCode = nil }
            pairingBusy = true
            return .success((code, Self.maxAttempts - attempts))
        }
    }
    /// Попытка закончилась (верно, неверно или обрыв).
    package func endPake() { lock.withLock { pairingBusy = false } }
    package func completePake(macPub: String, macName: String) {
        lock.withLock { knownMacs[macPub] = macName; v2Macs.insert(macPub); pairingCode = nil; pairingBusy = false }
    }
    package func noteV2(_ pub: String) { lock.withLock { _ = v2Macs.insert(pub) } }
    package func usedV2(_ pub: String) -> Bool { lock.withLock { v2Macs.contains(pub) } }
    /// `key-update`: заменить ключ Mac. nil — записано.
    package func replaceKey(_ old: String, with new: String) -> String? {
        lock.withLock {
            keyUpdates += 1
            if let keyUpdateError { return keyUpdateError }
            if old == new { return nil }
            guard knownMacs[new] == nil else { return "key-in-use" }
            guard let name = knownMacs.removeValue(forKey: old) else { return "unknown-key" }
            knownMacs[new] = name; v2Macs.remove(old); v2Macs.insert(new)
            return nil
        }
    }
    /// Тесты: Mac, связанный до v2.
    package func remember(_ pub: String, name: String = "Mac") { lock.withLock { knownMacs[pub] = name } }

    package func closePairing() { lock.withLock { pairingCode = nil } }
    package func forgetAll() { lock.withLock { knownMacs = [:] } }
    package func forget(_ pub: String) { lock.withLock { knownMacs[pub] = nil } }
    package func performLock() -> String? { lock.withLock { lockCount += 1; return lockError } }
    /// Команды питания (§6.8), которые «выполнил» двойник: ПК он, понятно, не выключает.
    package var powerCommands: [LinkClient.PowerCommand] { lock.withLock { powerLog } }
    private var powerLog: [LinkClient.PowerCommand] = []
    /// Тесты: что ответит ПК на `restart` / `shutdown` / `sleep` (nil — успех).
    package var powerError: String?
    /// Тесты: ПК молчит на команды питания (старый Share без §6.8 незнакомое пропускает).
    package var ignoresPower = false
    package func performPower(_ command: LinkClient.PowerCommand) -> String? {
        lock.withLock { powerLog.append(command); return powerError }
    }
    package func noteClipSync(on: Bool, secrets: Bool) { lock.withLock { clipSync = (on, secrets) } }
    package func receiveClipText(_ text: String) -> String? {
        lock.withLock {
            if let clipTextError { return clipTextError }
            clipTexts.append(text)
            return nil
        }
    }
    package func noteMacAck(_ id: String, error: String?) { lock.withLock { macAcks[id] = error } }
    package func openURL(_ url: String) -> String? {
        lock.withLock {
            if let openURLError { return openURLError }
            openedURLs.append(url)
            return nil
        }
    }
    package func writeClipboard(_ png: Data) -> String? {
        lock.withLock {
            if let clipError { return clipError }
            clipboardImage = png; clipCount += 1
            return nil
        }
    }
    package func noteClipStart() { lock.withLock { starts += 1 } }
    /// Файл: принять предложение. nil — отказ с причиной; иначе — с какого байта и как назовём.
    package func acceptFile(name: String, size: Int, sha256: String, batchSize: Int?) -> (offset: Int, name: String)? {
        lock.withLock {
            fileOffers += 1
            let have = partials["\(sha256)-\(size)"]?.count ?? 0
            lastAcceptOffset = have
            return (have, name)
        }
    }

    package func fileProblem(name: String, size: Int, batchSize: Int?) -> String? {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        if name.isEmpty || name.hasPrefix("/") || parts.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." }) { return "bad-name" }
        if (batchSize ?? size) > freeSpace { return "no-space" }
        return nil
    }

    package func appendPart(key: String, offset: Int, data: Data) -> Int? {
        lock.withLock {
            var part = partials[key] ?? Data()
            guard offset == part.count else { return nil }
            part.append(data)
            partials[key] = part
            return part.count
        }
    }

    /// Собрали — сверить sha256 и положить под свободным именем («отчёт (2).xlsx»). nil — не сошлось.
    package func completeFile(key: String, sha256: String, name: String) -> String? {
        lock.withLock {
            let data = partials.removeValue(forKey: key) ?? Data()
            guard LinkClipImage.sha256Hex(data) == sha256 else { return nil }
            var final = name, n = 2
            while files[final] != nil {
                let url = URL(fileURLWithPath: name)
                let ext = url.pathExtension, base = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
                final = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
                n += 1
            }
            files[final] = data
            return final
        }
    }

    package func dropPart(key: String) { lock.withLock { partials[key] = nil } }

    /// `file-target`: запомнить запрос; с `batch` — и папку пакета. nil — не отвечать.
    package func target(batch: String?) -> LinkDropTarget? {
        lock.withLock {
            targets.append(batch)
            if ignoresTarget { return nil }
            if let batch { batchTargets[batch] = dropTarget }
            return dropTarget
        }
    }

    /// Куда ляжет файл пакета: запомненная папка или «С Mac» (`file-offer` с незнакомым `batch`).
    package func target(forBatch batch: String?) -> LinkDropTarget {
        lock.withLock { batch.flatMap { batchTargets[$0] } ?? .fallback }
    }

    package func noteMacFileReply(_ message: LinkMessage) { lock.withLock { macReplies.append(message) } }

    package func isKnown(_ pub: String) -> Bool { lock.withLock { knownMacs[pub] != nil } }

    package enum PairCheck: Equatable { case ok, closed, burned, badCode(attemptsLeft: Int) }

    /// Проверка доказательства кода. Пятая ошибка сжигает код: нужен новый, блокировки по времени нет.
    package func checkPair(proof: String, message: String, now: Date = Date()) -> PairCheck {
        lock.withLock {
            guard let code = pairingCode, now < pairingExpires else { pairingCode = nil; return .closed }
            if LinkCrypto.proofMatches(proof, code: code, message: message) { return .ok }
            attempts += 1
            if attempts >= Self.maxAttempts { pairingCode = nil; return .burned }
            return .badCode(attemptsLeft: Self.maxAttempts - attempts)
        }
    }

    /// Сопряжение прошло: Mac запомнен, код больше не действует.
    package func completePairing(macPub: String, macName: String) -> String? {
        lock.withLock {
            guard let code = pairingCode else { return nil }
            knownMacs[macPub] = macName
            pairingCode = nil
            return code
        }
    }

    package func status(uptime: Int) -> LinkStatus {
        LinkStatus(name: name, os: "Windows (двойник)", uptime: uptime, app: "Mac Utils Share", version: version,
                   power: lock.withLock { power })
    }
}

/// Один вход на ПК: рукопожатие (§4), сопряжение (§5), `pong` и `status`.
package struct LinkPCSession {
    package enum Output: Equatable {
        case send(String)
        case close(UInt16)
        /// Рукопожатие закончено: Mac на связи (ключ, имя).
        case ready(macPub: String, macName: String)
        /// Двоичный кадр (кусок файла ПК → Mac).
        case binary(Data)
        /// v2: с этого места запечатывать / открывать этим ключом.
        case seal(LinkV2TrafficKey)
        case open(LinkV2TrafficKey)
    }

    /// Рукопожатие v2 на стороне ПК.
    private enum V2Phase { case waitAuth(LinkV2Handshake), waitPaired(LinkV2Handshake) }
    private var v2Phase: V2Phase?
    /// Сеанс v2: ключи есть.
    package private(set) var isV2 = false
    /// Попытка сопряжения этого соединения ещё не закончена.
    package private(set) var holdsPake = false
    private var thM: Data?

    private func encode(_ message: LinkMessage, id: String = LinkCodec.newID()) -> String {
        LinkCodec.encode(message, id: id, v: isV2 ? LinkV2.version : LinkWire.version)
    }

    private func fail(_ failure: LinkV2.Failure, attemptsLeft: Int? = nil) -> [Output] {
        fail(failure.code, "Двойник: \(failure.code)", close: failure.close, attemptsLeft: attemptsLeft)
    }

    private mutating func startV2(_ mac: LinkHello, _ text: String) -> [Output] {
        let kx = Curve25519.KeyAgreement.PrivateKey()
        isV2 = true
        let caps = core.caps.contains(LinkWire.Cap.keyUpdate) ? core.caps : core.caps + [LinkWire.Cap.keyUpdate]
        let reply = encode(.hello(LinkHello(role: "pc", app: "Mac Utils Share", version: core.version, caps: caps, pub: core.key.publicKey,
                                            nonce: LinkCrypto.newNonce(), kx: LinkCrypto.base64url(kx.publicKey.rawRepresentation))))
        guard let peerKx = mac.kx.flatMap(LinkCrypto.key), let macPub = LinkCrypto.key(mac.pub), let pcPub = LinkCrypto.key(core.key.publicKey),
              var h = try? LinkV2Handshake(ownKx: kx, peerKx: peerKx, macPub: macPub, pcPub: pcPub, macHello: Data(text.utf8), pcHello: Data(reply.utf8)),
              let sig = core.key.sign(linkV2: h.pcAuthInput) else { return fail(.badHandshake) }
        let keys = h.handshakeKeys
        if let code = core.errorBeforeAuth {
            return [.send(reply), .seal(keys.pcToMac), .open(keys.macToPC)] + fail(code, "", close: LinkWire.Close.auth)
        }
        let auth = encode(.pcAuth(sig: LinkCrypto.base64url(sig), fin: LinkCrypto.base64url(h.pcFin(sig: sig))))
        h.addPCAuth(Data(auth.utf8))
        v2Phase = .waitAuth(h)
        return [.send(reply), .seal(keys.pcToMac), .open(keys.macToPC), .send(auth)]
    }

    private mutating func pakeA(_ state: LinkV2Handshake, _ text: String, y: String) -> [Output] {
        var h = state
        if let refusal = core.pairRefusal { return fail(refusal.code, refusal.message, close: LinkWire.Close.pairing) }
        // Негодная точка попытки не тратит: `pake-b` не уйдёт.
        guard let ya = LinkCrypto.key(y), Ristretto255.isValid(ya), ya != Data(count: 32) else { return fail(.badHandshake) }
        let begun: (code: String, attemptsLeft: Int)
        switch core.beginPake() {
        case .failure(let failure): return fail(failure)
        case .success(let value): begun = value
        }
        holdsPake = true
        h.addPakeA(Data(text.utf8))
        guard let share = h.pakeShare(code: begun.code), (try? h.derivePake(own: share, peer: ya, ya: ya, yb: share.point)) != nil,
              let tag = h.pcTag else { return fail(.badHandshake) }
        let reply = encode(.pakeB(y: LinkCrypto.base64url(share.point), tag: LinkCrypto.base64url(tag), attemptsLeft: begun.attemptsLeft))
        h.addPakeB(Data(reply.utf8))
        v2Phase = .waitPaired(h)
        return [.send(reply)]
    }

    private mutating func macAuth(_ state: LinkV2Handshake, _ text: String, _ mac: LinkHello, sig: String, fin: String, name: String, tag: String?,
                                  pairing: Bool) -> [Output] {
        var h = state
        v2Phase = nil
        let tagOK = !pairing || h.checkMacTag(tag.flatMap(LinkCrypto.key) ?? Data())
        let authentic = (try? h.receiveMacAuth(Data(text.utf8), sig: LinkCrypto.data(fromBase64url: sig) ?? Data(),
                                               fin: LinkCrypto.data(fromBase64url: fin) ?? Data())) != nil
        // Любой ответ на `mac-auth` — уже под ключами сеанса.
        h = authentic ? h : { var x = state; x.addMacAuth(Data(text.utf8)); return x }()
        guard let keys = h.applicationKeys else { return fail(.badHandshake) }
        let switched: [Output] = [.seal(keys.pcToMac), .open(keys.macToPC)]
        if !authentic { return switched + fail(.badSignature) }
        if !tagOK { return switched + fail(.badCode) }
        if pairing {
            core.completePake(macPub: mac.pub, macName: name.isEmpty ? "Mac" : name)
            holdsPake = false
        } else {
            guard core.isKnown(mac.pub) else { return switched + fail("unknown-key", "Этот Mac не связан с ПК", close: LinkWire.Close.auth) }
            core.noteV2(mac.pub)
        }
        thM = h.thM
        macName = name
        return switched + becomeReady(mac)
    }

    private mutating func keyUpdate(_ mac: LinkHello, pub: String, sig: String, id: String) -> [Output] {
        guard let thM, let old = LinkCrypto.key(mac.pub), let new = LinkCrypto.key(pub),
              LinkV2.verify(pub: new, sig: LinkCrypto.data(fromBase64url: sig) ?? Data(),
                            message: LinkV2.keyUpdateInput(thM: thM, oldPub: old, newPub: new)) else {
            return [.send(encode(.ack(ok: false, error: "bad-signature"), id: id))]
        }
        if let error = core.replaceKey(mac.pub, with: pub) { return [.send(encode(.ack(ok: false, error: error), id: id))] }
        macHello?.pub = pub
        if core.dropsKeyUpdateAck { core.dropsKeyUpdateAck = false; return [.close(LinkWire.Close.normal)] }
        return [.send(encode(.ack(ok: true, error: nil), id: id))]
    }

    /// Тесты (§7.3): предложить Mac файл. Куски — после его `file-accept`, не больше 16 МиБ без `file-ack`.
    /// `fakeSize` — объявить другой размер (тесты: больше, чем пришлёт, или меньше).
    package mutating func offerFile(name: String, data: Data, file: UUID = UUID(), batch: String? = nil, batchSize: Int? = nil,
                                    sha256: String? = nil, fakeSize: Int? = nil) -> [Output] {
        outgoing = (file, data, 0, 0)
        let sha = sha256 ?? LinkClipImage.sha256Hex(data)
        let size = fakeSize ?? data.count
        return [.send(encode(.fileOffer(file: file.uuidString.lowercased(), name: name, size: size, sha256: sha, mime: nil,
                                                  batch: batch ?? file.uuidString.lowercased(), batchSize: batchSize ?? size)))]
    }

    package mutating func pumpOutgoing() -> [Output] {
        guard var o = outgoing else { return [] }
        var out: [Output] = []
        let limit = min(o.data.count, core.stopOutgoingAt ?? o.data.count)
        while o.next < limit, o.next - o.acked < LinkFile.window {
            let end = min(limit, o.next + LinkChunk.maxData)
            out.append(.binary(LinkChunk(kind: .file, transfer: o.id, offset: UInt64(o.next), data: o.data.subdata(in: o.next..<end)).encoded))
            o.next = end
        }
        outgoing = o
        return out
    }

    private let core: LinkPCCore
    private var serverNonce = LinkCrypto.newNonce()
    private var macHello: LinkHello?
    private var code: String?
    package private(set) var isReady = false
    package var macPub: String? { macHello?.pub }
    private var macName = ""
    /// Принимаемая картинка: id команды, передача, размер, sha256 и собранные байты.
    private var clip: (id: String, transfer: UUID, size: Int, sha256: String, data: Data)?
    /// Принимаемый файл: UUID, ключ недокачанного, sha256, размер, имя, сколько подтверждено.
    private var file: (id: UUID, key: String, sha256: String, size: Int, name: String, acked: Int)?
    /// Файл ПК → Mac (§7.3): UUID, байты, сколько отдано и сколько Mac подтвердил.
    private var outgoing: (id: UUID, data: Data, next: Int, acked: Int)?
    private let uptime: () -> Int

    package init(core: LinkPCCore, uptime: @escaping () -> Int = { Int(ProcessInfo.processInfo.systemUptime) }) {
        self.core = core; self.uptime = uptime
    }

    private func fail(_ code: String, _ message: String, close: UInt16, attemptsLeft: Int? = nil) -> [Output] {
        [.send(encode(.error(code: code, message: message, attemptsLeft: attemptsLeft))), .close(close)]
    }

    package mutating func handle(_ text: String, now: Date = Date()) -> [Output] {
        let frame: LinkFrame
        do { frame = try LinkCodec.decode(text) } catch {
            return fail("protocol", "Кадр не разобран", close: LinkWire.Close.protocolError)
        }
        // Рукопожатие v2: только по порядку.
        if let phase = v2Phase, let mac = macHello {
            switch (phase, frame.message) {
            case let (.waitAuth(h), .pakeA(y)): return pakeA(h, text, y: y)
            case let (.waitAuth(h), .macAuth(sig, fin, name, tag)): return macAuth(h, text, mac, sig: sig, fin: fin, name: name, tag: tag, pairing: false)
            case let (.waitPaired(h), .macAuth(sig, fin, name, tag)): return macAuth(h, text, mac, sig: sig, fin: fin, name: name, tag: tag, pairing: true)
            case (_, .error): return []
            default: return fail(.badHandshake)
            }
        }
        switch frame.message {
        case let .keyUpdate(pub, sig):
            guard isReady, isV2, let mac = macHello else { return [] }
            return keyUpdate(mac, pub: pub, sig: sig, id: frame.id)

        case .hello(let hello) where macHello == nil:
            guard hello.v >= 1 else { return fail("bad-version", "Версия протокола не поддерживается", close: LinkWire.Close.protocolError) }
            guard LinkCrypto.data(fromBase64url: hello.pub)?.count == 32, LinkCrypto.data(fromBase64url: hello.nonce) != nil else {
                return fail("protocol", "Нет ключа или nonce", close: LinkWire.Close.protocolError)
            }
            macHello = hello; core.macCaps = hello.caps
            if core.speaks >= LinkV2.version {
                if hello.v >= LinkV2.version { return startV2(hello, text) }
                // Отвечаем по v1, хотя умеем v2: метка в подписанном nonce.
                let raw = LinkCrypto.key(serverNonce) ?? Data(count: 32)
                serverNonce = LinkCrypto.base64url(raw.prefix(24) + LinkV2.downgradeMarker)
            }
            let message = LinkCrypto.message(.server, macPub: hello.pub, pcPub: core.key.publicKey, clientNonce: hello.nonce, serverNonce: serverNonce)
            // Без имени ПК и без «знаю ли этот ключ»: это — только после проверки Mac (ready, error).
            let reply = LinkHello(role: "pc", app: "Mac Utils Share", version: core.version, caps: core.caps, pub: core.key.publicKey,
                                  nonce: serverNonce, sig: core.key.sign(link: message))
            return [.send(encode(.hello(reply)))]

        case let .auth(sig, name):
            guard let mac = macHello, !isReady else { return fail("protocol", "auth до hello", close: LinkWire.Close.protocolError) }
            // Как MU Station (аудит F8): сначала подпись, потом список — по ответу на чужой ключ не видно, связан ли он.
            guard LinkCrypto.verify(pub: mac.pub, sig: sig, message: clientMessage(mac)) else {
                return fail("bad-signature", "Подпись Mac не сходится", close: LinkWire.Close.auth)
            }
            if core.speaks >= LinkV2.version {
                if core.usedV2(mac.pub) { return fail(.downgrade) }
                if !core.allowsLegacy { return fail(.updateRequired) }
            }
            guard core.isKnown(mac.pub) else { return fail("unknown-key", "Этот Mac не связан с ПК", close: LinkWire.Close.auth) }
            macName = name
            return becomeReady(mac)

        case let .pair(proof, sig, name):
            guard let mac = macHello, !isReady else { return fail("protocol", "pair до hello", close: LinkWire.Close.protocolError) }
            if let refusal = core.pairRefusal { return fail(refusal.code, refusal.message, close: LinkWire.Close.pairing) }
            if core.speaks >= LinkV2.version { return fail(.updateRequired) }
            let pairMessage = LinkCrypto.message(.pairMac, macPub: mac.pub, pcPub: core.key.publicKey, clientNonce: mac.nonce, serverNonce: serverNonce)
            switch core.checkPair(proof: proof, message: pairMessage, now: now) {
            case .closed: return fail("pairing-closed", "На ПК не открыто «Связать с Mac»", close: LinkWire.Close.pairing)
            case .burned: return fail("code-burned", "Код сгорел — откройте «Связать с Mac» заново", close: LinkWire.Close.pairing, attemptsLeft: 0)
            case .badCode(let left): return fail("bad-code", "Неверный код", close: LinkWire.Close.pairing, attemptsLeft: left)
            case .ok: break
            }
            guard LinkCrypto.verify(pub: mac.pub, sig: sig, message: clientMessage(mac)),
                  let code = core.completePairing(macPub: mac.pub, macName: name.isEmpty ? "Mac" : name) else {
                return fail("bad-signature", "Подпись Mac не сходится", close: LinkWire.Close.auth)
            }
            macName = name
            let pcMessage = LinkCrypto.message(.pairPC, macPub: mac.pub, pcPub: core.key.publicKey, clientNonce: mac.nonce, serverNonce: serverNonce)
            return [.send(encode(.paired(proof: LinkCrypto.proof(code: code, message: pcMessage))))] + becomeReady(mac)

        case .ping(let t):
            return isReady ? [.send(encode(.pong(t: t), id: frame.id))] : []

        case .lock:
            // Удалённые функции — только связанному Mac после `ready` (§6.1).
            guard isReady, let mac = macHello, core.isKnown(mac.pub) else {
                return [.send(encode(.error(code: "not-paired", message: "Команда только от связанного Mac", attemptsLeft: nil)))]
            }
            let error = core.performLock()
            return [.send(encode(.ack(ok: error == nil, error: error), id: frame.id))]

        case .restart, .shutdown, .sleep:
            // §6.8: только связанному Mac после `ready`. ПК без `"power-ctl"` — как MU Station до §6.8: на `shutdown`
            // `ack` `unsupported`, остальное — незнакомый тип, без ответа.
            guard isReady, let mac = macHello, core.isKnown(mac.pub) else {
                return [.send(encode(.error(code: "not-paired", message: "Команда только от связанного Mac", attemptsLeft: nil)))]
            }
            guard core.caps.contains(LinkWire.Cap.powerCtl), !core.ignoresPower else {
                if case .shutdown = frame.message { return [.send(encode(.ack(ok: false, error: "unsupported"), id: frame.id))] }
                return []
            }
            let command: LinkClient.PowerCommand
            switch frame.message {
            case .restart(let force): command = .restart(force: force)
            case .shutdown(let force): command = .shutdown(force: force)
            default: command = .sleep
            }
            let error = core.performPower(command)
            return [.send(encode(.ack(ok: error == nil, error: error), id: frame.id))]

        case let .clipImage(transfer, size, sha256, width, height):
            guard isReady, let mac = macHello, core.isKnown(mac.pub) else {
                return [.send(encode(.error(code: "not-paired", message: "Команда только от связанного Mac", attemptsLeft: nil)))]
            }
            guard size <= LinkClipImage.maxBytes, size > 0, width <= LinkClipImage.maxSide, height <= LinkClipImage.maxSide,
                  let id = UUID(uuidString: transfer) else {
                clip = nil
                return [.send(encode(.ack(ok: false, error: "too-large"), id: frame.id))]
            }
            // Новая передача выбрасывает недособранную прежнюю (как на Windows).
            clip = (frame.id, id, size, sha256.lowercased(), Data())
            core.noteClipStart()
            return []

        case let .clipSync(on, secrets):
            guard isReady, let mac = macHello, core.isKnown(mac.pub) else { return [] }
            core.noteClipSync(on: on, secrets: secrets)
            return []

        case .clipText(let text):
            guard isReady, let mac = macHello, core.isKnown(mac.pub) else {
                return [.send(encode(.error(code: "not-paired", message: "Команда только от связанного Mac", attemptsLeft: nil)))]
            }
            guard core.caps.contains(LinkWire.Cap.clipText) else {
                return [.send(encode(.ack(ok: false, error: "unsupported"), id: frame.id))]
            }
            let error = text.utf8.count > LinkClipImage.maxTextBytes ? "too-large" : core.receiveClipText(text)
            return [.send(encode(.ack(ok: error == nil, error: error), id: frame.id))]

        case .openURL(let url):
            guard isReady, let mac = macHello, core.isKnown(mac.pub) else {
                return [.send(encode(.error(code: "not-paired", message: "Команда только от связанного Mac", attemptsLeft: nil)))]
            }
            guard core.caps.contains(LinkWire.Cap.openURL) else {
                return [.send(encode(.ack(ok: false, error: "unsupported"), id: frame.id))]
            }
            // ПК проверяет ссылку сам, как Windows (§6.5): только http/https.
            let scheme = URL(string: url)?.scheme?.lowercased()
            let error = (scheme == "http" || scheme == "https") ? core.openURL(url) : "bad-url"
            return [.send(encode(.ack(ok: error == nil, error: error), id: frame.id))]

        case let .ack(ok, error):
            // Ответ Mac на текст или картинку буфера с ПК (§6.4).
            core.noteMacAck(frame.id, error: ok ? nil : (error ?? "failed"))
            return []

        case let .fileOffer(fileID, name, size, sha256, _, batch, batchSize):
            guard isReady, let mac = macHello, core.isKnown(mac.pub) else {
                return [.send(encode(.fileCancel(file: fileID, reason: "not-paired")))]
            }
            guard let id = UUID(uuidString: fileID) else { return [.send(encode(.fileCancel(file: fileID, reason: "bad-name")))] }
            if let problem = core.fileProblem(name: name, size: size, batchSize: batchSize) {
                return [.send(encode(.fileCancel(file: fileID, reason: problem)))]
            }
            guard let accepted = core.acceptFile(name: name, size: size, sha256: sha256.lowercased(), batchSize: batchSize) else { return [] }
            let key = "\(sha256.lowercased())-\(size)"
            file = (id, key, sha256.lowercased(), size, accepted.name, accepted.offset)
            // ПК с `files-drop` говорит, куда ляжет файл: запомненная по `file-target` папка пакета или «С Mac».
            let target = core.caps.contains(LinkWire.Cap.filesDrop) ? core.target(forBatch: batch) : nil
            var out: [Output] = [.send(encode(.fileAccept(file: fileID, offset: accepted.offset, name: accepted.name, target: target)))]
            if accepted.offset == size { out += finishFile() }
            return out

        case let .fileCancel(fileID, _, sha256, size):
            guard isReady, let mac = macHello, core.isKnown(mac.pub) else { return [] }
            if let o = outgoing, o.id.uuidString.lowercased() == fileID.lowercased() {
                core.noteMacFileReply(frame.message)
                outgoing = nil
                return []
            }
            if let f = file, f.id.uuidString.lowercased() == fileID.lowercased() { core.dropPart(key: f.key); file = nil }
            // Отменили без связи — недокачанное по ключу, даже если в этом подключении файл не шёл.
            if let sha256, let size { core.dropPart(key: "\(sha256.lowercased())-\(size)") }
            return []

        case let .fileTarget(batch, drag, nil):
            guard isReady, let mac = macHello, core.isKnown(mac.pub), core.caps.contains(LinkWire.Cap.filesDrop) else { return [] }
            // Как ПК (§7.2): без `drag` — «С Mac».
            guard drag != nil else { return [.send(encode(.fileTarget(batch: nil, target: .fallback), id: frame.id))] }
            guard let target = core.target(batch: batch) else { return [] }
            return [.send(encode(.fileTarget(batch: nil, target: target), id: frame.id))]

        case let .fileAccept(fileID, offset, _, _):
            // Mac принял файл ПК (§7.3): куски с `offset`.
            guard isReady, var o = outgoing, o.id.uuidString.lowercased() == fileID.lowercased() else { return [] }
            core.noteMacFileReply(frame.message)
            o.next = offset; o.acked = offset
            outgoing = o
            return pumpOutgoing()

        case let .fileAck(fileID, offset):
            guard isReady, var o = outgoing, o.id.uuidString.lowercased() == fileID.lowercased() else { return [] }
            core.noteMacFileReply(frame.message)
            o.acked = max(o.acked, offset)
            outgoing = o
            return pumpOutgoing()

        case let .fileDone(fileID, _):
            guard isReady, let o = outgoing, o.id.uuidString.lowercased() == fileID.lowercased() else { return [] }
            core.noteMacFileReply(frame.message)
            outgoing = nil
            return []

        case .unpair:
            guard isReady, let mac = macHello else { return [] }
            core.forget(mac.pub)
            isReady = false
            return [.close(LinkWire.Close.normal)]

        default:
            // Незнакомые и прочие сообщения — без ответа и без разрыва.
            return []
        }
    }

    /// Двоичный кадр (§7): кусок картинки буфера — по порядку, без пропусков; собрали `size` — проверка и `ack`.
    package mutating func handleBinary(_ frame: Data) -> [Output] {
        if let chunk = LinkChunk(frame), chunk.kind == .file { return handleFileChunk(chunk) }
        guard isReady, var c = clip, let chunk = LinkChunk(frame), chunk.kind == .clipImage, chunk.transfer == c.transfer else { return [] }
        guard chunk.offset == UInt64(c.data.count), c.data.count + chunk.data.count <= c.size else {
            clip = nil
            return [.send(encode(.ack(ok: false, error: "bad-image"), id: c.id))]
        }
        c.data.append(chunk.data)
        guard c.data.count == c.size else { clip = c; return [] }
        clip = nil
        if core.ignoresClip { return [] }
        guard LinkClipImage.isPNG(c.data), LinkClipImage.sha256Hex(c.data) == c.sha256 else {
            return [.send(encode(.ack(ok: false, error: "bad-image"), id: c.id))]
        }
        let error = core.writeClipboard(c.data)
        return [.send(encode(.ack(ok: error == nil, error: error), id: c.id))]
    }

    private mutating func handleFileChunk(_ chunk: LinkChunk) -> [Output] {
        guard isReady, var f = file, chunk.transfer == f.id else { return [] }
        let fileID = f.id.uuidString.lowercased()
        guard let have = core.appendPart(key: f.key, offset: Int(chunk.offset), data: chunk.data), have <= f.size else {
            core.dropPart(key: f.key)
            file = nil
            return [.send(encode(.fileCancel(file: fileID, reason: "io")))]
        }
        var out: [Output] = []
        if !core.holdFileAcks, have - f.acked >= LinkFile.ackEvery || have == f.size {
            f.acked = have
            out.append(.send(encode(.fileAck(file: fileID, offset: have))))
        }
        file = f
        if have == f.size { out += finishFile() }
        return out
    }

    private mutating func finishFile() -> [Output] {
        guard let f = file else { return [] }
        file = nil
        let fileID = f.id.uuidString.lowercased()
        guard let saved = core.completeFile(key: f.key, sha256: f.sha256, name: f.name) else {
            return [.send(encode(.fileCancel(file: fileID, reason: "bad-hash")))]
        }
        return [.send(encode(.fileDone(file: fileID, name: saved)))]
    }

    private func clientMessage(_ mac: LinkHello) -> String {
        LinkCrypto.message(.client, macPub: mac.pub, pcPub: core.key.publicKey, clientNonce: mac.nonce, serverNonce: serverNonce)
    }

    private mutating func becomeReady(_ mac: LinkHello) -> [Output] {
        isReady = true
        return [.send(encode(.ready(name: core.name))), .send(encode(.status(core.status(uptime: uptime())))),
                .ready(macPub: mac.pub, macName: macName)]
    }
}

/// Двойник ПК на 127.0.0.1 (самопроверка и тесты): WebSocket-сервер Network.framework только на петле — снаружи к нему
/// не подключиться, брандмауэр macOS петлю не фильтрует. Порт — свободный, выбирает система.
package final class LinkTwinServer: @unchecked Sendable {
    package let core: LinkPCCore
    private let queue = DispatchQueue(label: "com.mruzhynskyi.macutils.link.twin")
    private var listener: NWListener?
    private var sessions: [ObjectIdentifier: (LinkConnection, LinkPCSession)] = [:]
    /// Тесты: отвечать на `ping` (false — ПК «завис», Mac должен заметить тишину).
    package var answersPing = true
    /// Тесты: оборвать соединения (как обрыв сети), получив столько кусков картинки с начала передачи; `dropsLeft` — сколько раз.
    package var dropAtChunk: Int?
    package var dropsLeft = 1
    private var chunksInTransfer = 0
    package private(set) var port: UInt16 = 0
    /// Сколько раз Mac дошёл до `ready` (каждое переподключение +1).
    package private(set) var readyCount = 0
    package var onReady: ((String) -> Void)?

    package init(core: LinkPCCore) { self.core = core }

    /// Поднять на 127.0.0.1. `port` 0 — любой свободный; после `stop()` можно поднять на том же порту.
    package func start(port wanted: UInt16 = 0) throws {
        let parameters = LinkConnection.websocketParameters()
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        // Только петля: локальный адрес задаётся явно, а не «все интерфейсы».
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: wanted) ?? .any)
        let listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        var failure: NWError?
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let error): failure = error; ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else { listener.cancel(); throw NWError.posix(.ETIMEDOUT) }
        if let failure { listener.cancel(); throw failure }
        self.listener = listener
        port = listener.port?.rawValue ?? 0
    }

    /// Остановить: слушатель и все соединения (как выключенный ПК).
    package func stop() {
        queue.sync {
            listener?.cancel(); listener = nil
            for (c, _) in sessions.values { c.cancel() }
            sessions = [:]
        }
    }

    /// Оборвать соединения без кадра close, слушатель оставить (как обрыв сети).
    package func dropConnections() {
        queue.sync {
            for (c, _) in sessions.values { c.cancel() }
            sessions = [:]
        }
    }

    package var connectionCount: Int { queue.sync { sessions.count } }

    /// Тесты (§6.4): ПК кладёт текст в буфер Mac. Возвращает id команды; ответ Mac — в `core.macAcks`.
    @discardableResult
    package func pushClipText(_ text: String) -> String {
        let id = LinkCodec.newID()
        queue.sync { for (c, s) in sessions.values where s.isReady { c.send(.clipText(text: text), id: id) } }
        return id
    }

    /// Тесты (§6.4): ПК кладёт картинку (PNG) в буфер Mac — `clip-image` и куски вида 2, как Mac → ПК.
    @discardableResult
    package func pushClipImage(_ png: Data, sha256: String? = nil) -> String {
        let id = LinkCodec.newID()
        let transfer = UUID()
        queue.sync {
            for (c, s) in sessions.values where s.isReady {
                c.send(.clipImage(transfer: transfer.uuidString.lowercased(), size: png.count,
                                                   sha256: sha256 ?? LinkClipImage.sha256Hex(png), width: 1, height: 1), id: id)
                for chunk in LinkChunk.split(png, kind: .clipImage, transfer: transfer) { c.sendBinary(chunk.encoded) }
            }
        }
        return id
    }

    /// Тесты (§7.3): ПК шлёт файл Mac на связи. Ответы Mac — в `core.macFileReplies`.
    package func pushFile(name: String, data: Data, file: UUID = UUID(), batch: String? = nil, batchSize: Int? = nil, sha256: String? = nil,
                          fakeSize: Int? = nil) {
        queue.sync {
            for (id, (c, s)) in sessions where s.isReady {
                var session = s
                let outputs = session.offerFile(name: name, data: data, file: file, batch: batch, batchSize: batchSize, sha256: sha256,
                                                fakeSize: fakeSize)
                sessions[id] = (c, session)
                for case .send(let text) in outputs { c.send(text) }
            }
        }
    }

    /// Тесты (§7.3): снова отдать куски файла ПК → Mac (после смены `core.stopOutgoingAt`).
    package func pumpOutgoing() {
        queue.sync {
            for (id, (c, s)) in sessions where s.isReady {
                var session = s
                let outputs = session.pumpOutgoing()
                sessions[id] = (c, session)
                for case .binary(let d) in outputs { c.sendBinary(d) }
            }
        }
    }

    /// Тесты (§7.3): ПК отменяет файл; с `sha256` и `size` — Mac убирает недокачанное с этим ключом.
    package func pushCancel(file: UUID, reason: String = "cancelled", sha256: String? = nil, size: Int? = nil) {
        queue.sync {
            for (c, s) in sessions.values where s.isReady {
                c.send(.fileCancel(file: file.uuidString.lowercased(), reason: reason, sha256: sha256, size: size))
            }
        }
    }

    /// «Отвязать» на ПК: Mac на связи получает `unpair`, ключ забывается.
    package func unpair(_ macPub: String) {
        queue.sync {
            core.forget(macPub)
            for (id, (c, s)) in sessions where s.macPub == macPub {
                sessions[id] = nil
                guard s.isReady else { c.close(code: LinkWire.Close.normal); continue }
                // Как на Windows: `unpair`, закрывает Mac; свой close — запасной, чтобы не обогнать `unpair`.
                c.send(.unpair)
                queue.asyncAfter(deadline: .now() + 1) { c.close(code: LinkWire.Close.normal) }
            }
        }
    }

    private func accept(_ nw: NWConnection) {
        // Только петля: всё остальное — сразу закрыть.
        if case let .hostPort(host, _) = nw.endpoint, !"\(host)".hasPrefix("127.0.0.1"), !"\(host)".hasPrefix("::1") {
            nw.cancel(); return
        }
        let connection = LinkConnection(nw, queue: queue)
        let id = ObjectIdentifier(connection)
        sessions[id] = (connection, LinkPCSession(core: core))
        connection.onText = { [weak self] text in self?.handle(text, id: id) }
        connection.onBinary = { [weak self] data in self?.handleBinary(data, id: id) }
        connection.onClose = { [weak self] _, _ in
            if self?.sessions.removeValue(forKey: id)?.1.holdsPake == true { self?.core.endPake() }
        }
        connection.onBadRecord = { [weak self] in self?.badRecord(id) }
        connection.start()
    }

    /// Сколько записей не принято (`bad-record`).
    package private(set) var badRecords = 0
    private func badRecord(_ id: ObjectIdentifier) {
        badRecords += 1
        guard let (c, _) = sessions[id] else { return }
        c.send(.error(code: LinkV2.Failure.badRecord.code, message: "", attemptsLeft: nil))
        c.close(code: LinkV2.Failure.badRecord.close)
    }

    private func handleBinary(_ data: Data, id: ObjectIdentifier) {
        guard var entry = sessions[id] else { return }
        chunksInTransfer += 1
        if let n = dropAtChunk, chunksInTransfer >= n, dropsLeft > 0 {
            dropsLeft -= 1
            chunksInTransfer = 0
            for (c, _) in sessions.values { c.cancel() }
            sessions = [:]
            return
        }
        let outputs = entry.1.handleBinary(data)
        sessions[id] = entry
        for case .send(let s) in outputs { entry.0.send(s) }
        for case .binary(let d) in outputs { entry.0.sendBinary(d) }
    }

    private func handle(_ text: String, id: ObjectIdentifier) {
        guard let entry = sessions[id] else { return }
        let connection = entry.0
        var session = entry.1
        let message = (try? LinkCodec.decode(text))?.message
        if !answersPing, case .ping? = message { return }
        if case .clipImage? = message { chunksInTransfer = 0 }
        if case .fileOffer? = message { chunksInTransfer = 0 }
        let outputs = session.handle(text)
        sessions[id] = (connection, session)
        for output in outputs {
            switch output {
            case .send(let s): connection.send(s)
            case .binary(let d): connection.sendBinary(d)
            case .seal(let key): connection.seal(with: key)
            case .open(let key): connection.open(with: key)
            case .close(let code): connection.close(code: code)
            case .ready(let pub, _):
                readyCount += 1
                // Новое подключение того же Mac заменяет старое.
                for (other, (c, s)) in sessions where other != id && s.isReady && s.macPub == pub {
                    c.close(code: LinkWire.Close.replaced)
                }
                onReady?(pub)
            }
        }
    }
}
