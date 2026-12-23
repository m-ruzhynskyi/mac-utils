import Foundation
import MULinkCrypto
import Network

// MARK: - Пара

/// Связанный ПК: адрес, ключ ПК и имя. Ключ устройства Mac хранит `ShareIdentity`, здесь — только ключ ПК.
package struct LinkPair: Codable, Equatable, Sendable {
    package var host: String
    package var pcKey: String
    /// Имя, которое сообщил ПК (из его настроек).
    package var pcName: String
    /// Своё имя ПК на этом Mac («Переименовать»); nil — как сообщил ПК.
    package var customName: String?
    package var pairedAt: Date
    /// 2 — пара уже говорила по v2: на v1 с этим ПК Mac больше не соглашается. Сбрасывает только новое сопряжение.
    package var proto: Int?
    /// Каким ключом Mac подписывается этому ПК; nil — ключом трансляции (пары до v2).
    package var macKey: LinkMacKey?
    package init(host: String, pcKey: String, pcName: String, customName: String? = nil, pairedAt: Date = Date(),
                 proto: Int? = nil, macKey: LinkMacKey? = nil) {
        self.host = host; self.pcKey = pcKey; self.pcName = pcName; self.customName = customName; self.pairedAt = pairedAt
        self.proto = proto; self.macKey = macKey
    }

    package var requiresV2: Bool { (proto ?? 1) >= 2 }

    /// Как показывать ПК: своё имя, иначе имя от ПК, иначе «ПК».
    package var displayName: String {
        let custom = customName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !custom.isEmpty { return custom }
        return pcName.isEmpty ? L("ПК") : pcName
    }
}

/// Ключ Mac у этого ПК: `pending` — смена отправлена, ответа ещё не было (ПК мог успеть её записать).
package enum LinkMacKey: String, Codable, Sendable { case pending, link }

package protocol LinkPairStorage: Sendable {
    func load() -> LinkPair?
    func save(_ pair: LinkPair) throws
    func clear() throws
}

/// `~/Library/Application Support/Mac Utils/mu-link.json`, права 0600 (секретов нет, но чужим знать адрес ПК незачем).
package struct FileLinkPairStorage: LinkPairStorage {
    package let url: URL
    package init(url: URL) { self.url = url }

    package static var standard: FileLinkPairStorage {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mac Utils", isDirectory: true)
        return FileLinkPairStorage(url: folder.appendingPathComponent("mu-link.json"))
    }

    package func load() -> LinkPair? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(LinkPair.self, from: data)
    }

    package func save(_ pair: LinkPair) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try encoder.encode(pair).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    package func clear() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}

/// Пара в памяти: тесты и самопроверка (настоящие настройки не трогаются).
package final class MemoryLinkPairStorage: LinkPairStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var pair: LinkPair?
    package init(_ pair: LinkPair? = nil) { self.pair = pair }
    package func load() -> LinkPair? { lock.withLock { pair } }
    package func save(_ pair: LinkPair) throws { lock.withLock { self.pair = pair } }
    package func clear() throws { lock.withLock { pair = nil } }
}

// MARK: - Соединение WebSocket (Network.framework)

/// Одно соединение WebSocket поверх `NWConnection`: текстовые кадры, закрытие с кодом. Все колбэки — на `queue`.
/// Клиент Mac только подключается; слушающая сторона (`LinkTwinServer`) есть только в самопроверке и тестах, на 127.0.0.1.
package final class LinkConnection: @unchecked Sendable {
    package let connection: NWConnection
    private let queue: DispatchQueue
    package var onReady: (() -> Void)?
    package var onText: ((String) -> Void)?
    /// Двоичный кадр (§7): куски картинки буфера и, позже, файлов.
    package var onBinary: ((Data) -> Void)?
    /// Конец соединения: код закрытия от другой стороны (если пришёл) и описание ошибки сети.
    package var onClose: ((_ code: UInt16?, _ error: String?) -> Void)?
    /// Кадр нарушил протокол v2 (подмена, повтор, открытый кадр в защищённом сеансе, неверный UTF-8): соединению конец.
    package var onBadRecord: (() -> Void)?
    /// v2: ключи записей. Задаются вместе, после пары `hello`, и меняются на границе рукопожатия (hs → ap).
    private var sealer: LinkV2Sealer?
    private var opener: LinkV2Opener?
    private var broken = false
    private var finished = false
    private var closeCode: UInt16?

    package static func websocketParameters() -> NWParameters {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = LinkWire.maxMessageBytes
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 5
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        return parameters
    }

    /// Исходящее подключение (клиент Mac).
    package convenience init(url: URL, queue: DispatchQueue) {
        self.init(NWConnection(to: .url(url), using: Self.websocketParameters()), queue: queue)
    }

    /// Входящее (двойник ПК).
    package init(_ connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    package func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready: self.onReady?(); self.receive()
            // `waiting` — подключиться не вышло (ПК выключен, порт закрыт): повторяет не Network.framework, а клиент.
            case .waiting(let error): self.finish(error: Self.describe(error))
            case .failed(let error): self.finish(error: Self.describe(error))
            case .cancelled: self.finish(error: nil)
            default: break
            }
        }
        connection.start(queue: queue)
    }

    /// С этого места исходящие кадры запечатываются этим ключом; счётчик — с нуля.
    package func seal(with key: LinkV2TrafficKey) { sealer = LinkV2Sealer(key) }
    /// С этого места принимаются только записи, запечатанные этим ключом; счётчик — с нуля.
    package func open(with key: LinkV2TrafficKey) { opener = LinkV2Opener(key) }
    /// Сеанс v2: оба направления защищены.
    package var isSecured: Bool { sealer != nil && opener != nil }

    /// Сообщение с версией этого сеанса в `v`.
    package func send(_ message: LinkMessage, id: String = LinkCodec.newID()) {
        send(LinkCodec.encode(message, id: id, v: isSecured ? LinkV2.version : LinkWire.version))
    }

    /// Запечатать; nil — запись не помещается или ключ исчерпан (2³² записей): закрыть и подключиться заново.
    private func sealed(_ kind: LinkV2Record.Kind, _ plain: Data) -> Data? {
        if let record = sealer?.seal(kind, plain) { return record }
        close(code: LinkWire.Close.normal)
        return nil
    }

    package func send(_ text: String) {
        guard !finished else { return }
        if sealer != nil {
            if let record = sealed(.text, Data(text.utf8)) { sendRaw(record, sent: nil) }
            return
        }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    /// Двоичный кадр; `sent` — когда Network.framework отдал его в сокет (для отсчёта ожидания ответа).
    package func sendBinary(_ data: Data, sent: (@Sendable () -> Void)? = nil) {
        guard !finished else { return }
        guard sealer != nil else { return sendRaw(data, sent: sent) }
        if let record = sealed(.chunk, data) { sendRaw(record, sent: sent) }
    }

    private func sendRaw(_ data: Data, sent: (@Sendable () -> Void)?) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .binary)
        let context = NWConnection.ContentContext(identifier: "binary", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in sent?() })
    }

    /// Закрыть с кодом: кадр close, затем разрыв.
    package func close(code: UInt16 = LinkWire.Close.normal) {
        guard !finished else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
        metadata.closeCode = code == LinkWire.Close.normal ? .protocolCode(.normalClosure) : .privateCode(code)
        let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
        // «Передано стеку» — ещё не «ушло в сеть»: сразу `cancel()` обрывает и кадры перед close (так терялся `unpair`
        // сразу после другого кадра). Даём очереди уйти; обычно другая сторона закроет сама раньше.
        connection.send(content: nil, contentContext: context, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.queue.asyncAfter(deadline: .now() + 0.25) { self?.connection.cancel() }
        })
        // Если другая сторона не читает — не ждём.
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.connection.cancel() }
    }

    /// Разрыв без кадра close (обрыв сети в тестах).
    package func cancel() { connection.cancel() }

    private func receive() {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, !self.finished else { return }
            if let error { self.finish(error: Self.describe(error)); return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            switch metadata?.opcode {
            case .text?:
                if let data { self.receivedText(data) }
            case .close?:
                self.closeCode = metadata.map { Self.code($0.closeCode) }
                self.connection.cancel()
                return
            case .binary?:
                if let data { self.receivedBinary(data) }
            default: break // ping/pong отвечает Network.framework
            }
            if !self.finished { self.receive() }
        }
    }

    /// Открытый текст: в защищённом сеансе его не бывает. Журнал рукопожатия хеширует принятые байты, поэтому неверный
    /// UTF-8 (строка отличалась бы от провода) — тоже конец.
    private func receivedText(_ data: Data) {
        guard !broken else { return }
        guard opener == nil else { return failRecord() }
        deliver(data)
    }

    private func receivedBinary(_ data: Data) {
        guard !broken else { return }
        guard opener != nil else { onBinary?(data); return }
        guard let record = try? opener?.open(data) else { return failRecord() }
        switch record.kind {
        case .text: deliver(record.plain)
        case .chunk: onBinary?(record.plain)
        }
    }

    /// Первая же ошибка записи окончательна: соединение закрывается не мгновенно, и пришедшее до закрытия уже не читается.
    private func failRecord() {
        broken = true
        onBadRecord?()
    }

    private func deliver(_ data: Data) {
        let text = String(decoding: data, as: UTF8.self)
        guard text.utf8.elementsEqual(data) else { return failRecord() }
        onText?(text)
    }

    private func finish(error: String?) {
        guard !finished else { return }
        finished = true
        sealer = nil; opener = nil
        let handler = onClose
        onClose = nil; onText = nil; onReady = nil; onBinary = nil; onBadRecord = nil
        connection.cancel()
        handler?(closeCode, error)
    }

    private static func code(_ c: NWProtocolWebSocket.CloseCode) -> UInt16 {
        switch c {
        case .protocolCode(let p): return p.rawValue
        case .applicationCode(let v), .privateCode(let v): return v
        @unknown default: return 0
        }
    }

    private static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code): return "\(code)"
        case .dns(let code): return "dns \(code)"
        default: return "\(error)"
        }
    }
}
