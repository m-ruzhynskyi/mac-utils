import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import MULinkCrypto
import UniformTypeIdentifiers

/// Протокол MU Link: версия 1 (наследие) и кадры версии 2 (криптография — `MULinkCrypto`). Описание — `docs/mu-link-protocol.md` (одинаковый файл в ветках Mac и Windows),
/// общие векторы — `Tests/Fixtures/mu-link/vectors.json`.
package enum LinkWire {
    package static let version = 1
    package static let port: UInt16 = 47130
    package static let path = "/mu-link"
    /// Пульс: Mac шлёт `ping` раз в 5 с; без единого кадра 15 с связь считается потерянной.
    package static let pingInterval: TimeInterval = 5
    package static let silenceTimeout: TimeInterval = 15
    package static let handshakeTimeout: TimeInterval = 10
    /// Сколько ждать `ack` на команду (`lock`): нет ответа — «ПК не подтвердил».
    package static let commandTimeout: TimeInterval = 3
    /// Что умеет ПК версии 1.
    package enum Cap {
        package static let lock = "lock"
        /// Общий буфер (§6.4): ПК принимает `clip-sync` и `clip-text`, шлёт свой буфер Mac.
        package static let clipText = "clip-text"
        /// Открыть ссылку на ПК (§6.5): только http/https, браузер по умолчанию.
        package static let openURL = "open-url"
        /// Картинка в буфер ПК (§6.2).
        package static let clipImage = "clip-image"
        /// Файлы Mac → ПК (§7).
        package static let files = "files"
        /// ПК шлёт `session` в `status` (§6.6).
        package static let session = "session"
        /// ПК шлёт `load` в `status` (§6.6).
        package static let load = "load"
        /// ПК шлёт `wol` в `status` — Mac из той же сети может его разбудить (§6.7).
        package static let wol = "wol"
        /// Перезагрузка, выключение и сон ПК по команде человека с Mac (§6.8): `restart`, `shutdown`, `sleep`.
        /// Не `"shutdown"`: так ранние беты объявляли удалённое автовыключение, Mac эту строку не читает.
        package static let powerCtl = "power-ctl"
        /// ПК кладёт брошенные в MU Stream файлы в папку под курсором (§7.2): `file-target`, `kind`/`folder` в `file-accept`.
        package static let filesDrop = "files-drop"
        /// ПК умеет слать файлы на Mac (§7.3).
        package static let filesOut = "files-out"
        /// Mac принимает файлы с ПК (§7.3) — в `caps` hello Mac.
        package static let filesIn = "files-in"
        /// ПК принимает смену ключа Mac внутри сеанса v2 (`key-update`).
        package static let keyUpdate = "key-update"
    }
    /// Пауза перед повтором: 1, 2, 5, 10, 30, 30… с. Сбрасывается после `ready`.
    package static let retryDelays: [TimeInterval] = [1, 2, 5, 10, 30]
    /// Самый длинный текстовый кадр.
    package static let maxFrameBytes = 1 << 20
    /// Самое длинное сообщение WebSocket: кадр и обвязка запечатанной записи v2.
    package static let maxMessageBytes = maxFrameBytes + LinkV2Record.overhead
    /// От `hello` ПК по v2 до `ready`: обычное подключение и сопряжение.
    package static let v2HandshakeTimeout: TimeInterval = 3
    package static let v2PairingTimeout: TimeInterval = 5

    /// Коды закрытия WebSocket.
    package enum Close {
        package static let normal: UInt16 = 1000
        package static let protocolError: UInt16 = 4400
        package static let auth: UInt16 = 4401
        package static let pairing: UInt16 = 4403
        package static let timeout: UInt16 = 4408
        package static let replaced: UInt16 = 4409
        /// Откат на v1 или сопряжение со старой стороной.
        package static let upgrade: UInt16 = 4426
    }

    /// `ws://<host>:47130/mu-link`; IPv6 — в скобках. nil — пустой или кривой адрес.
    package static func url(host rawHost: String, port: UInt16 = port) -> URL? {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty, !host.contains("/"), !host.contains(" ") else { return nil }
        let bracketed = host.contains(":") ? "[\(host)]" : host
        return URL(string: "ws://\(bracketed):\(port)\(path)")
    }
}

// MARK: - Кадры

/// `hello`: Mac → ПК и ПК → Mac (у ПК ещё `sig`). Без имён: имена — только после проверки подписи (§4).
package struct LinkHello: Equatable, Sendable {
    package var role: String
    package var app: String
    package var version: String
    package var caps: [String]
    package var pub: String
    package var nonce: String
    package var sig: String?
    /// v2: одноразовый X25519. Старый ПК поле не знает и отвечает по v1.
    package var kx: String?
    package var v: Int = LinkWire.version

    package init(role: String, app: String, version: String, caps: [String] = [], pub: String, nonce: String,
                 sig: String? = nil, kx: String? = nil, v: Int = LinkWire.version) {
        self.role = role; self.app = app; self.version = version; self.caps = caps
        self.pub = pub; self.nonce = nonce; self.sig = sig; self.kx = kx; self.v = v
    }
}

/// Питание ПК — ДБЖ (§6.3), только чтение. Первые три поля — с первой версии; остальные добавлены позже и у старого Share
/// отсутствуют (тогда nil / false: Mac показывает только «от сети / от батареи»). Поля выключения из ранних бет
/// (`shutdownBy`, `shutdownInSec`, `shuttingDown`) удалены вместе с автовыключением по ДБЖ, Mac их не читает (ручное выключение — §6.8).
package struct LinkPower: Equatable, Sendable {
    package enum Source: String, Sendable { case ac, battery, unknown }
    /// Откуда Share берёт состояние ДБЖ.
    package enum Via: String, Sendable { case viewpower, nut, windows }
    package var source: Source
    package var percent: Int?
    package var minutesLeft: Int?
    package var via: Via?
    /// Сколько секунд ПК уже на батарее (только при `battery`).
    package var onBatterySec: Int?
    /// ДБЖ сообщил «батарея садится».
    package var low: Bool

    package init(source: Source = .unknown, percent: Int? = nil, minutesLeft: Int? = nil, via: Via? = nil, onBatterySec: Int? = nil,
                 low: Bool = false) {
        self.source = source; self.percent = percent; self.minutesLeft = minutesLeft; self.via = via
        self.onBatterySec = onBatterySec; self.low = low
    }
}

/// Сеанс Windows, в котором работает приложение ПК (§6.6). Старый ПК не шлёт — nil в `LinkStatus`.
package struct LinkSession: Equatable, Sendable {
    package enum Kind: String, Sendable { case console, rdp, unknown }
    package enum State: String, Sendable { case active, locked, disconnected, unknown }
    package var kind: Kind
    package var state: State
    /// Имя компьютера-клиента RDP (у консоли пусто).
    package var client: String
    /// RDP — с одного из Mac на связи MU Link (по адресу или имени).
    package var fromLinkedMac: Bool
    /// Буфер переносит сам RDP с этого Mac: общий буфер MU Link стоит в обе стороны.
    package var clipboardViaRdp: Bool
    /// Секунды без ввода в сеансе.
    package var idleSec: Int?

    package init(kind: Kind, state: State, client: String = "", fromLinkedMac: Bool = false, clipboardViaRdp: Bool = false,
                 idleSec: Int? = nil) {
        self.kind = kind; self.state = state; self.client = client; self.fromLinkedMac = fromLinkedMac
        self.clipboardViaRdp = clipboardViaRdp; self.idleSec = idleSec
    }
}

/// Куда ляжет файл на ПК (§7.2 «Папка под курсором»): окно Проводника, рабочий стол или «С Mac».
package struct LinkDropTarget: Equatable, Sendable {
    package enum Kind: String, Sendable { case folder, desktop, `default` }
    package var kind: Kind
    /// Имя папки для человека (последняя часть пути) — только у `.folder`.
    package var folder: String?
    package init(kind: Kind, folder: String? = nil) { self.kind = kind; self.folder = kind == .folder ? folder : nil }
    package static let fallback = LinkDropTarget(kind: .default)
}

/// Нагрузка ПК (§6.6): любое поле может быть nil.
package struct LinkLoad: Equatable, Sendable {
    package var cpu: Int?
    package var mem: Int?
    package var diskFreeGB: Int?
    package var uptime: Int?
    package init(cpu: Int? = nil, mem: Int? = nil, diskFreeGB: Int? = nil, uptime: Int? = nil) {
        self.cpu = cpu; self.mem = mem; self.diskFreeGB = diskFreeGB; self.uptime = uptime
    }
}

/// Обновление приложения ПК (§6.6): скачанная версия и когда поставится (`night` | `idle` | `manual`).
package struct LinkUpdate: Equatable, Sendable {
    package var pending: String?
    package var when: String?
    package init(pending: String? = nil, when: String? = nil) { self.pending = pending; self.when = when }
}

/// «Разбудить ПК» (§6.7): MAC-адрес адаптера ПК и его адрес IPv4 в своей сети с длиной префикса.
package struct LinkWol: Equatable, Sendable, Codable {
    /// «0A:1B:2C:3D:4E:5F» — шесть байт, заглавные, через двоеточие.
    package var mac: String
    package var ip: String
    package var prefix: Int
    package init(mac: String, ip: String, prefix: Int) { self.mac = mac; self.ip = ip; self.prefix = prefix }

    /// Шесть байт MAC-адреса; nil — не адрес.
    package var macBytes: [UInt8]? {
        let parts = mac.split(whereSeparator: { $0 == ":" || $0 == "-" })
        guard parts.count == 6 else { return nil }
        let bytes = parts.compactMap { $0.count == 2 ? UInt8($0, radix: 16) : nil }
        return bytes.count == 6 && bytes != [0, 0, 0, 0, 0, 0] ? bytes : nil
    }
}

/// `status` от ПК.
package struct LinkStatus: Equatable, Sendable {
    package var name: String
    package var os: String
    /// Сколько работает Windows, секунды.
    package var uptime: Int
    package var app: String
    package var version: String
    package var power: LinkPower
    /// Поля §6.6 — добавочные: старый ПК их не шлёт (nil), Mac тогда показывает строку короче.
    package var session: LinkSession?
    package var load: LinkLoad?
    package var update: LinkUpdate?
    /// §6.7, добавочное: ПК без «Разбудить» его не шлёт.
    package var wol: LinkWol?
    package init(name: String, os: String, uptime: Int, app: String, version: String, power: LinkPower = LinkPower(),
                 session: LinkSession? = nil, load: LinkLoad? = nil, update: LinkUpdate? = nil, wol: LinkWol? = nil) {
        self.name = name; self.os = os; self.uptime = uptime; self.app = app; self.version = version; self.power = power
        self.session = session; self.load = load; self.update = update; self.wol = wol
    }
}

package enum LinkMessage: Equatable, Sendable {
    case hello(LinkHello)
    /// Имя Mac — здесь, после проверки подписи ПК, а не в `hello`.
    case auth(sig: String, name: String)
    case pair(proof: String, sig: String, name: String)
    case paired(proof: String)
    /// Имя ПК — после проверки Mac.
    case ready(name: String)
    // Рукопожатие v2 — только внутри запечатанных записей.
    case pcAuth(sig: String, fin: String)
    case pakeA(y: String)
    case pakeB(y: String, tag: String, attemptsLeft: Int?)
    /// `tag` — только при сопряжении.
    case macAuth(sig: String, fin: String, name: String, tag: String?)
    /// Mac → ПК после `ready`: отдельный ключ MU Link вместо ключа трансляции. Ответ — `ack`.
    case keyUpdate(pub: String, sig: String)
    case ping(t: Int64)
    case pong(t: Int64)
    case status(LinkStatus)
    /// Mac → ПК: заблокировать Windows. Ответ — `ack` с тем же `id`.
    case lock
    /// Mac → ПК: общий буфер включён/выключен (§6.4); `secrets` — передавать ли скрытое (пароли). Без ответа.
    case clipSync(on: Bool, secrets: Bool)
    /// Текст буфера (§6.4), в обе стороны. Ответ — `ack` с тем же `id`.
    case clipText(text: String)
    /// Mac → ПК: открыть ссылку в браузере ПК (§6.5). Ответ — `ack` с тем же `id`.
    case openURL(url: String)
    /// Mac → ПК: перезагрузить Windows (§6.8). `force` — закрыть программы без сохранения. Ответ — `ack`.
    case restart(force: Bool)
    /// Mac → ПК: выключить Windows (§6.8). `force` — закрыть программы без сохранения. Ответ — `ack`.
    case shutdown(force: Bool)
    /// Mac → ПК: сон (§6.8). Ответ — `ack`.
    case sleep
    /// Ответ на команду: `ok` и причина, если не вышло (`unsupported`, `not-paired`, код ошибки Windows).
    case ack(ok: Bool, error: String?)
    /// Отвязка: получивший стирает пару и закрывает соединение.
    case unpair
    /// Mac → ПК: картинка в буфер (§6.2); следом двоичные кадры вида 2 с тем же `transfer`. Ответ — `ack` с тем же `id`.
    case clipImage(transfer: String, size: Int, sha256: String, width: Int, height: Int)
    /// Mac → ПК: файл (§7). `name` — путь в пакете через «/», `batchSize` — сколько байт осталось в пакете с этим файлом.
    case fileOffer(file: String, name: String, size: Int, sha256: String, mime: String?, batch: String?, batchSize: Int?)
    /// Принимаю с `offset` (> 0 — докачка); `name` — как файл будет назван. ПК с `files-drop` добавляет `target` —
    /// куда на самом деле ляжет файл (§7.2). Mac → ПК (§7.3) — без `target`.
    case fileAccept(file: String, offset: Int, name: String?, target: LinkDropTarget? = nil)
    /// §7.2 «Папка под курсором». Mac → ПК: `target` nil, `at: "cursor"`, `drag` (UUID перетаскивания), необяз. `batch`
    /// (с ним ПК запоминает папку пакета). ПК → Mac: ответ с тем же `id` и `target`.
    case fileTarget(batch: String?, drag: String? = nil, target: LinkDropTarget?)
    /// ПК → Mac: записано до `offset` (каждые 4 МиБ и в конце).
    case fileAck(file: String, offset: Int)
    /// ПК → Mac: sha256 сошёлся, файл на месте под именем `name`.
    case fileDone(file: String, name: String?)
    /// Любая сторона: отказ или отмена (`cancelled`, `not-paired`, `no-space`, `bad-name`, `bad-hash`, `io`).
    /// С `sha256` и `size` (Mac → ПК) — удалить недокачанное с этим ключом, даже если файл не идёт в этом подключении
    /// (отменили без связи — Mac говорит после переподключения).
    case fileCancel(file: String, reason: String, sha256: String? = nil, size: Int? = nil)
    case error(code: String, message: String, attemptsLeft: Int?)
    /// Незнакомый тип (новая версия протокола): игнорируется, связь не рвётся.
    case unknown(type: String)

    package var type: String {
        switch self {
        case .hello: return "hello"
        case .auth: return "auth"
        case .pair: return "pair"
        case .paired: return "paired"
        case .ready: return "ready"
        case .pcAuth: return "pc-auth"
        case .pakeA: return "pake-a"
        case .pakeB: return "pake-b"
        case .macAuth: return "mac-auth"
        case .keyUpdate: return "key-update"
        case .ping: return "ping"
        case .pong: return "pong"
        case .status: return "status"
        case .lock: return "lock"
        case .clipSync: return "clip-sync"
        case .clipText: return "clip-text"
        case .openURL: return "open-url"
        case .restart: return "restart"
        case .shutdown: return "shutdown"
        case .sleep: return "sleep"
        case .ack: return "ack"
        case .unpair: return "unpair"
        case .clipImage: return "clip-image"
        case .fileOffer: return "file-offer"
        case .fileAccept: return "file-accept"
        case .fileTarget: return "file-target"
        case .fileAck: return "file-ack"
        case .fileDone: return "file-done"
        case .fileCancel: return "file-cancel"
        case .error: return "error"
        case .unknown(let type): return type
        }
    }
}

/// Разобранный кадр: версия отправителя, `id` и сообщение.
package struct LinkFrame: Equatable, Sendable {
    package var v: Int
    package var id: String
    package var message: LinkMessage
    package init(v: Int = LinkWire.version, id: String, message: LinkMessage) { self.v = v; self.id = id; self.message = message }
}

package enum LinkDecodeError: Error, Equatable {
    /// Не JSON-объект, нет `type`/`v`, слишком большой кадр или у знакомого типа нет обязательного поля.
    case malformed(String)
}

package enum LinkCodec {
    /// Новый `id` кадра: 8 случайных байт в hex.
    package static func newID() -> String {
        (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    package static func decode(_ text: String) throws -> LinkFrame {
        guard text.utf8.count <= LinkWire.maxFrameBytes else { throw LinkDecodeError.malformed("слишком большой кадр") }
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)), let o = object as? [String: Any] else {
            throw LinkDecodeError.malformed("не JSON-объект")
        }
        guard let type = o["type"] as? String, !type.isEmpty else { throw LinkDecodeError.malformed("нет type") }
        guard let v = int(o["v"]) else { throw LinkDecodeError.malformed("нет v") }
        let id = (o["id"] as? String).map { String($0.prefix(64)) } ?? ""
        func str(_ key: String) throws -> String {
            guard let s = o[key] as? String else { throw LinkDecodeError.malformed("\(type): нет \(key)") }
            return s
        }
        let message: LinkMessage
        switch type {
        case "hello":
            message = .hello(LinkHello(role: try str("role"), app: (o["app"] as? String) ?? "", version: (o["version"] as? String) ?? "",
                                       caps: (o["caps"] as? [Any])?.compactMap { $0 as? String } ?? [],
                                       pub: try str("pub"), nonce: try str("nonce"), sig: o["sig"] as? String, kx: o["kx"] as? String, v: v))
        case "auth": message = .auth(sig: try str("sig"), name: name(o["name"]))
        case "pair": message = .pair(proof: try str("proof"), sig: try str("sig"), name: name(o["name"]))
        case "paired": message = .paired(proof: try str("proof"))
        case "ready": message = .ready(name: name(o["name"]))
        case "pc-auth": message = .pcAuth(sig: try str("sig"), fin: try str("fin"))
        case "pake-a": message = .pakeA(y: try str("Y"))
        case "pake-b": message = .pakeB(y: try str("Y"), tag: try str("tag"), attemptsLeft: int(o["attemptsLeft"]))
        case "mac-auth": message = .macAuth(sig: try str("sig"), fin: try str("fin"), name: name(o["name"]), tag: o["tag"] as? String)
        case "key-update": message = .keyUpdate(pub: try str("pub"), sig: try str("sig"))
        case "ping": message = .ping(t: int64(o["t"]) ?? 0)
        case "pong": message = .pong(t: int64(o["t"]) ?? 0)
        case "status":
            let p = o["power"] as? [String: Any]
            let power = LinkPower(source: (p?["source"] as? String).flatMap(LinkPower.Source.init(rawValue:)) ?? .unknown,
                                  percent: int(p?["percent"]), minutesLeft: int(p?["minutesLeft"]),
                                  via: (p?["via"] as? String).flatMap(LinkPower.Via.init(rawValue:)),
                                  onBatterySec: int(p?["onBatterySec"]), low: (p?["low"] as? Bool) ?? false)
            message = .status(LinkStatus(name: (o["name"] as? String) ?? "", os: (o["os"] as? String) ?? "",
                                         uptime: int(o["uptime"]) ?? 0, app: (o["app"] as? String) ?? "",
                                         version: (o["version"] as? String) ?? "", power: power,
                                         session: (o["session"] as? [String: Any]).map(session),
                                         load: (o["load"] as? [String: Any]).map(load),
                                         update: (o["update"] as? [String: Any]).map(update),
                                         wol: (o["wol"] as? [String: Any]).flatMap(wol)))
        case "lock": message = .lock
        case "clip-sync": message = .clipSync(on: (o["on"] as? Bool) ?? false, secrets: (o["secrets"] as? Bool) ?? false)
        case "clip-text": message = .clipText(text: try str("text"))
        case "open-url": message = .openURL(url: try str("url"))
        case "restart": message = .restart(force: (o["force"] as? Bool) ?? false)
        case "shutdown": message = .shutdown(force: (o["force"] as? Bool) ?? false)
        case "sleep": message = .sleep
        case "ack": message = .ack(ok: (o["ok"] as? Bool) ?? false, error: o["error"] as? String)
        case "unpair": message = .unpair
        case "clip-image":
            guard let size = int(o["size"]), let width = int(o["width"]), let height = int(o["height"]) else {
                throw LinkDecodeError.malformed("clip-image: нет size, width или height")
            }
            message = .clipImage(transfer: try str("transfer"), size: size, sha256: try str("sha256"), width: width, height: height)
        case "file-offer":
            guard let size = int(o["size"]), size >= 0 else { throw LinkDecodeError.malformed("file-offer: нет size") }
            message = .fileOffer(file: try str("file"), name: try str("name"), size: size, sha256: try str("sha256"),
                                 mime: o["mime"] as? String, batch: o["batch"] as? String, batchSize: int(o["batchSize"]))
        case "file-accept":
            message = .fileAccept(file: try str("file"), offset: max(0, int(o["offset"]) ?? 0), name: o["name"] as? String,
                                  target: dropTarget(o))
        case "file-target":
            message = .fileTarget(batch: o["batch"] as? String, drag: o["drag"] as? String, target: dropTarget(o))
        case "file-ack":
            message = .fileAck(file: try str("file"), offset: max(0, int(o["offset"]) ?? 0))
        case "file-done": message = .fileDone(file: try str("file"), name: o["name"] as? String)
        case "file-cancel":
            message = .fileCancel(file: try str("file"), reason: (o["reason"] as? String) ?? "", sha256: o["sha256"] as? String, size: int(o["size"]))
        case "error":
            message = .error(code: (o["code"] as? String) ?? "protocol", message: (o["message"] as? String) ?? "",
                             attemptsLeft: int(o["attemptsLeft"]))
        default: message = .unknown(type: type)
        }
        return LinkFrame(v: v, id: id, message: message)
    }

    package static func encode(_ frame: LinkFrame) -> String {
        var o: [String: Any] = ["v": frame.v, "type": frame.message.type, "id": frame.id]
        switch frame.message {
        case .hello(let h):
            o.merge(["role": h.role, "app": h.app, "version": h.version, "caps": h.caps, "pub": h.pub, "nonce": h.nonce]) { $1 }
            if let sig = h.sig { o["sig"] = sig }
            if let kx = h.kx { o["kx"] = kx }
        case let .auth(sig, name): o["sig"] = sig; o["name"] = name
        case let .pair(proof, sig, name): o["proof"] = proof; o["sig"] = sig; o["name"] = name
        case .paired(let proof): o["proof"] = proof
        case .ready(let name): o["name"] = name
        case let .pcAuth(sig, fin): o["sig"] = sig; o["fin"] = fin
        case .pakeA(let y): o["Y"] = y
        case let .pakeB(y, tag, attemptsLeft):
            o["Y"] = y; o["tag"] = tag
            if let attemptsLeft { o["attemptsLeft"] = attemptsLeft }
        case let .macAuth(sig, fin, name, tag):
            o["sig"] = sig; o["fin"] = fin; o["name"] = name
            if let tag { o["tag"] = tag }
        case let .keyUpdate(pub, sig): o["pub"] = pub; o["sig"] = sig
        case .unknown, .lock, .unpair, .sleep: break
        case .restart(let force), .shutdown(let force): o["force"] = force
        case let .clipSync(on, secrets): o["on"] = on; o["secrets"] = secrets
        case .clipText(let text): o["text"] = text
        case .openURL(let url): o["url"] = url
        case let .clipImage(transfer, size, sha256, width, height):
            o.merge(["transfer": transfer, "size": size, "sha256": sha256, "width": width, "height": height]) { $1 }
        case let .fileOffer(file, name, size, sha256, mime, batch, batchSize):
            o.merge(["file": file, "name": name, "size": size, "sha256": sha256]) { $1 }
            if let mime { o["mime"] = mime }
            if let batch { o["batch"] = batch }
            if let batchSize { o["batchSize"] = batchSize }
        case let .fileAccept(file, offset, name, target):
            o["file"] = file; o["offset"] = offset
            if let name { o["name"] = name }
            if let target { o["kind"] = target.kind.rawValue; if let f = target.folder { o["folder"] = f } }
        case let .fileTarget(batch, drag, target):
            if let drag { o["drag"] = drag }
            if let target {
                o["kind"] = target.kind.rawValue
                if let f = target.folder { o["folder"] = f }
            } else {
                o["at"] = "cursor"
            }
            if let batch { o["batch"] = batch }
        case let .fileAck(file, offset): o["file"] = file; o["offset"] = offset
        case let .fileDone(file, name): o["file"] = file; if let name { o["name"] = name }
        case let .fileCancel(file, reason, sha256, size):
            o["file"] = file; o["reason"] = reason
            if let sha256 { o["sha256"] = sha256 }
            if let size { o["size"] = size }
        case let .ack(ok, error): o["ok"] = ok; if let error { o["error"] = error }
        case .ping(let t), .pong(let t): o["t"] = t
        case .status(let s):
            var power: [String: Any] = ["source": s.power.source.rawValue, "percent": s.power.percent as Any? ?? NSNull(),
                                        "minutesLeft": s.power.minutesLeft as Any? ?? NSNull()]
            // Поля §6.3 — только когда известны: кадр старого вида остаётся байт в байт прежним.
            if let via = s.power.via { power["via"] = via.rawValue }
            if let sec = s.power.onBatterySec { power["onBatterySec"] = sec }
            if s.power.low { power["low"] = true }
            o.merge(["name": s.name, "os": s.os, "uptime": s.uptime, "app": s.app, "version": s.version, "power": power]) { $1 }
            // §6.6 — только когда есть: кадр без них остаётся байт в байт прежним.
            if let x = s.session {
                o["session"] = ["kind": x.kind.rawValue, "state": x.state.rawValue, "client": x.client, "fromLinkedMac": x.fromLinkedMac,
                                "clipboardViaRdp": x.clipboardViaRdp, "idleSec": x.idleSec as Any? ?? NSNull()]
            }
            if let x = s.load {
                o["load"] = ["cpu": x.cpu as Any? ?? NSNull(), "mem": x.mem as Any? ?? NSNull(),
                             "diskFreeGB": x.diskFreeGB as Any? ?? NSNull(), "uptime": x.uptime as Any? ?? NSNull()]
            }
            if let x = s.update { o["update"] = ["pending": x.pending as Any? ?? NSNull(), "when": x.when as Any? ?? NSNull()] }
            if let x = s.wol { o["wol"] = ["mac": x.mac, "ip": x.ip, "prefix": x.prefix] }
        case let .error(code, message, attemptsLeft):
            o["code"] = code; o["message"] = message
            if let attemptsLeft { o["attemptsLeft"] = attemptsLeft }
        }
        let data = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    package static func encode(_ message: LinkMessage, id: String = newID(), v: Int = LinkWire.version) -> String {
        encode(LinkFrame(v: v, id: id, message: message))
    }

    /// Имя устройства из кадра: строка до 60 символов без управляющих; нет — пусто.
    /// `session` §6.6: незнакомые `kind` / `state` — `unknown`, имя клиента не длиннее 64.
    private static func session(_ o: [String: Any]) -> LinkSession {
        LinkSession(kind: (o["kind"] as? String).flatMap(LinkSession.Kind.init(rawValue:)) ?? .unknown,
                    state: (o["state"] as? String).flatMap(LinkSession.State.init(rawValue:)) ?? .unknown,
                    client: String(((o["client"] as? String) ?? "").prefix(64)),
                    fromLinkedMac: (o["fromLinkedMac"] as? Bool) ?? false, clipboardViaRdp: (o["clipboardViaRdp"] as? Bool) ?? false,
                    idleSec: int(o["idleSec"]))
    }

    /// `kind` / `folder` (§7.2): незнакомый `kind` — «С Mac»; нет `kind` — nil. Имя папки — до 120 символов без управляющих.
    private static func dropTarget(_ o: [String: Any]) -> LinkDropTarget? {
        guard let raw = o["kind"] as? String else { return nil }
        let folder = (o["folder"] as? String).map { String($0.unicodeScalars.filter { $0.value >= 0x20 }.prefix(120).map(Character.init)) }
        return LinkDropTarget(kind: LinkDropTarget.Kind(rawValue: raw) ?? .default, folder: folder?.isEmpty == true ? nil : folder)
    }

    private static func load(_ o: [String: Any]) -> LinkLoad {
        LinkLoad(cpu: int(o["cpu"]), mem: int(o["mem"]), diskFreeGB: int(o["diskFreeGB"]), uptime: int(o["uptime"]))
    }

    /// `wol` (§6.7): только правильный MAC, адрес IPv4 и префикс 8…30; иначе поля нет — «Разбудить» не показываем.
    private static func wol(_ o: [String: Any]) -> LinkWol? {
        guard let mac = o["mac"] as? String, let ip = o["ip"] as? String, let prefix = int(o["prefix"]), (8...30).contains(prefix),
              isIPv4(ip) else { return nil }
        let w = LinkWol(mac: mac.uppercased().replacingOccurrences(of: "-", with: ":"), ip: ip, prefix: prefix)
        return w.macBytes == nil ? nil : w
    }

    private static func isIPv4(_ s: String) -> Bool {
        var addr = in_addr()
        return s.count <= 15 && inet_pton(AF_INET, s, &addr) == 1
    }

    private static func update(_ o: [String: Any]) -> LinkUpdate {
        LinkUpdate(pending: (o["pending"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(32)) },
                   when: o["when"] as? String)
    }

    private static func name(_ value: Any?) -> String {
        String(((value as? String) ?? "").unicodeScalars.filter { $0.value >= 0x20 }.prefix(60).map(Character.init))
    }

    /// Целое из JSON: `NSNumber` без дробной части (`true`/`false` не считаются числом).
    private static func int(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        guard d.isFinite, d.rounded() == d, abs(d) < 9e15 else { return nil }
        return Int(d)
    }

    private static func int64(_ value: Any?) -> Int64? { int(value).map(Int64.init) }
}

// MARK: - Криптография

/// Подпись устройства: публичный ключ Ed25519, подпись канонической строки `mu-link/1` и байтов v2 (`mu-link/2 …`).
/// В приложении — `ShareIdentity` (ключ трансляции), в тестах и двойнике — `LinkKey`.
package protocol LinkSigner: Sendable {
    var publicKey: String { get }
    func sign(link message: String) -> String
    /// Подпись v2, 64 байта; nil — эти байты ключ не подписывает.
    func sign(linkV2 message: Data) -> Data?
}

/// Ключ Ed25519: отдельный ключ MU Link этого Mac (`LinkIdentity`), двойник ПК, самопроверка, тесты.
package struct LinkKey: LinkSigner {
    private let key: Curve25519.Signing.PrivateKey
    package init() { key = Curve25519.Signing.PrivateKey() }
    /// Из 32-байтного seed (векторы тестов).
    package init?(seed: Data) {
        guard let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else { return nil }
        key = k
    }
    package var publicKey: String { LinkCrypto.base64url(key.publicKey.rawRepresentation) }
    package func sign(link message: String) -> String {
        LinkCrypto.base64url((try? key.signature(for: Data(message.utf8))) ?? Data())
    }
    package func sign(linkV2 message: Data) -> Data? {
        LinkV2.isSigningInput(message) ? try? key.signature(for: message) : nil
    }
}

package enum LinkCrypto {
    package enum Kind: String { case server, client, pairMac = "pair-mac", pairPC = "pair-pc" }

    /// `mu-link/1\n<kind>\n<macPub>\n<pcPub>\n<clientNonce>\n<serverNonce>`.
    package static func message(_ kind: Kind, macPub: String, pcPub: String, clientNonce: String, serverNonce: String) -> String {
        "mu-link/1\n\(kind.rawValue)\n\(macPub)\n\(pcPub)\n\(clientNonce)\n\(serverNonce)"
    }

    /// Проверка подписи Ed25519; любая ошибка — false.
    package static func verify(pub: String, sig: String, message: String) -> Bool {
        guard pub.utf8.count == 43, let pubData = data(fromBase64url: pub), pubData.count == 32,
              let sigData = data(fromBase64url: sig), sigData.count == 64,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: pubData) else { return false }
        return key.isValidSignature(sigData, for: Data(message.utf8))
    }

    /// Доказательство кода: HMAC-SHA256 строки ключом «6 цифр кода» (UTF-8), base64url.
    package static func proof(code: String, message: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: Data(code.utf8)))
        return base64url(Data(mac))
    }

    /// Сравнение доказательств за постоянное время.
    package static func proofMatches(_ proof: String, code: String, message: String) -> Bool {
        guard let given = data(fromBase64url: proof), given.count == 32 else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(given, authenticating: Data(message.utf8),
                                                      using: SymmetricKey(data: Data(code.utf8)))
    }

    /// 32 случайных байта в base64url.
    package static func newNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64url(Data(bytes))
    }

    /// Код сопряжения: 6 цифр, равномерно.
    package static func newCode() -> String { String(format: "%06d", Int.random(in: 0...999_999)) }

    /// Отпечаток `a1b2-c3d4-e5f6-0718`: первые 8 байт SHA-256 публичного ключа (как у share).
    package static func fingerprint(_ pub: String) -> String? {
        guard let raw = data(fromBase64url: pub), raw.count == 32 else { return nil }
        let hex = SHA256.hash(data: raw).prefix(8).map { String(format: "%02x", $0) }.joined()
        return stride(from: 0, to: 16, by: 4).map { i in
            String(hex[hex.index(hex.startIndex, offsetBy: i)..<hex.index(hex.startIndex, offsetBy: i + 4)])
        }.joined(separator: "-")
    }

    package static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Ровно 32 байта в base64url: ключ, точка, nonce, тег.
    package static func key(_ text: String) -> Data? {
        guard text.utf8.count == 43, let raw = data(fromBase64url: text), raw.count == 32 else { return nil }
        return raw
    }

    /// Строго: только алфавит base64url, без `=` и пробелов.
    package static func data(fromBase64url text: String) -> Data? {
        guard !text.isEmpty, text.utf8.count % 4 != 1,
              text.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2D || $0 == 0x5F })
        else { return nil }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}

// MARK: - Двоичные кадры (§7)

/// Двоичный кадр: «ML», версия 1, вид, UUID передачи (16 байт), смещение (uint64 big-endian), данные до 256 КиБ.
package struct LinkChunk: Equatable, Sendable {
    package enum Kind: UInt8, Sendable { case file = 1, clipImage = 2 }
    package static let headerSize = 28
    package static let maxData = 256 * 1024

    package var kind: Kind
    package var transfer: UUID
    package var offset: UInt64
    package var data: Data

    package init(kind: Kind, transfer: UUID, offset: UInt64, data: Data) {
        self.kind = kind; self.transfer = transfer; self.offset = offset; self.data = data
    }

    package var encoded: Data {
        var out = Data([0x4D, 0x4C, 1, kind.rawValue])
        withUnsafeBytes(of: transfer.uuid) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: offset.bigEndian) { out.append(contentsOf: $0) }
        out.append(data)
        return out
    }

    /// nil — не наш кадр (подпись, версия, вид), короткий или слишком длинный.
    package init?(_ frame: Data) {
        let b = [UInt8](frame.prefix(LinkChunk.headerSize))
        guard b.count == LinkChunk.headerSize, b[0] == 0x4D, b[1] == 0x4C, b[2] == 1, let kind = Kind(rawValue: b[3]),
              frame.count - LinkChunk.headerSize <= LinkChunk.maxData else { return nil }
        let u = Array(b[4..<20])
        transfer = UUID(uuid: (u[0], u[1], u[2], u[3], u[4], u[5], u[6], u[7], u[8], u[9], u[10], u[11], u[12], u[13], u[14], u[15]))
        offset = b[20..<28].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        self.kind = kind
        data = frame.dropFirst(LinkChunk.headerSize).withUnsafeBytes { Data($0) }
    }

    /// Куски картинки по порядку (§6.2).
    package static func split(_ data: Data, kind: Kind, transfer: UUID) -> [LinkChunk] {
        stride(from: 0, to: data.count, by: maxData).map { start in
            LinkChunk(kind: kind, transfer: transfer, offset: UInt64(start),
                      data: data.subdata(in: data.startIndex + start ..< data.startIndex + min(start + maxData, data.count)))
        }
    }
}

/// Пределы картинки в буфер ПК (§6.2).
package enum LinkClipImage {
    package static let maxBytes = 32 * 1024 * 1024
    package static let maxSide = 16_384
    /// Текст общего буфера (§6.4): до 512 КиБ UTF-8 — кадр не больше 1 МиБ с запасом на экранирование JSON.
    package static let maxTextBytes = 512 * 1024
    /// Ответ ПК после последнего куска — до 10 с.
    package static let ackTimeout: TimeInterval = 10
    /// Повтор после обрыва — один раз и только если снимку меньше 30 с.
    package static let retryWindow: TimeInterval = 30
    package static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    package static func isPNG(_ data: Data) -> Bool { data.prefix(8).elementsEqual(pngSignature) }

    package static func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Снимок → PNG для буфера ПК (Windows кладёт его в буфер как изображение). nil — не закодировался.
    package static func png(from image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// nil — можно слать; иначе код ошибки протокола (`too-large`, `bad-image`).
    package static func problem(png: Data, width: Int, height: Int) -> String? {
        guard isPNG(png) else { return "bad-image" }
        guard png.count <= maxBytes, width > 0, height > 0, width <= maxSide, height <= maxSide else { return "too-large" }
        return nil
    }
}
