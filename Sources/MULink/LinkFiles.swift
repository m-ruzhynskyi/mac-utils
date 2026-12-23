import CryptoKit
import Foundation

/// Пределы и шаги передачи файлов (§7).
package enum LinkFile {
    /// ПК подтверждает записанное каждые 4 МиБ; без подтверждения в полёте не больше 16 МиБ.
    package static let ackEvery = 4 * 1024 * 1024
    package static let window = 16 * 1024 * 1024
    /// Больше этого — предупредить человека до начала (предела размера нет).
    package static let warnBytes: Int64 = 2 * 1024 * 1024 * 1024

    /// SHA-256 первых `limit` байт файла (nil — всего файла) потоком по 1 МиБ. nil — не прочитать или файл короче
    /// `limit` (стал меньше после броска). `cancelled` проверяется между кусками.
    package static func sha256Hex(of url: URL, limit: Int? = nil, cancelled: () -> Bool = { false }) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var read = 0
        while limit.map({ read < $0 }) ?? true {
            if cancelled() { return nil }
            // nil — конец файла; ошибка чтения — исключение.
            let want = limit.map { min(1 << 20, $0 - read) } ?? (1 << 20)
            let chunk: Data?
            do { chunk = try handle.read(upToCount: want) } catch { return nil }
            guard let data = chunk, !data.isEmpty else { break }
            hasher.update(data: data)
            read += data.count
        }
        if let limit, read < limit { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Файлы Mac → ПК через MU Link (§7): один пакет за раз, файлы по очереди. sha256 — до предложения;
/// куски вида 1 по 256 КиБ, следующий — когда предыдущий ушёл в сокет и в полёте меньше 16 МиБ без `file-ack`.
/// Обрыв — ждём переподключения (пока не отменят) и предлагаем тот же файл снова: ПК отвечает, с какого байта докачать.
/// Всё состояние — на очереди клиента.
package final class LinkFileSender: @unchecked Sendable {
    /// Файл пакета: что читать и как назвать на ПК (путь внутри пакета через «/»).
    package struct Item: Equatable, Sendable {
        package var url: URL
        package var name: String
        package var size: Int
        package init(url: URL, name: String, size: Int) { self.url = url; self.name = name; self.size = size }
    }

    package enum Result: Equatable, Sendable {
        /// Всё на ПК; `names` — как назвал ПК (при совпадении имён — «отчёт (2).xlsx»), `skipped` — имена, которые ПК не принял.
        case done(names: [String], skipped: [String])
        case cancelled
        /// ПК без `files` (старый Share).
        case unsupported
        /// `no-space`, `not-paired`, `bad-hash`, `io`, `read` (не прочитать файл на Mac) и т. п.
        case failed(String)
    }

    package enum Event: Equatable, Sendable {
        /// Считаю контрольную сумму файла `index`.
        case preparing(index: Int)
        /// Отправлено `bytes` из `total` (весь пакет), идёт файл `index`.
        case progress(bytes: Int, total: Int, index: Int)
        /// Связи нет — ждём ПК (докачка, когда вернётся).
        case waiting
        /// Куда ляжет пакет на ПК (§7.2): ответ на `file-target` или поле `file-accept`.
        case target(LinkDropTarget)
        case finished(Result)
    }

    private unowned let client: LinkClient
    private var queue: DispatchQueue { client.queue }

    private struct Batch {
        var id: String
        var items: [Item]
        var index = 0
        var doneBytes = 0
        var names: [String] = []
        var skipped: [String] = []
        var hashes: [Int: String] = [:]
        var onEvent: (Event) -> Void
        var cancelled = false
    }

    /// Текущий файл на текущем подключении.
    private struct Current {
        var fileID: String
        var sha: String
        var accepted = false
        var handle: FileHandle?
        var next = 0
        var acked = 0
        var sending = false
        var generation: Int
        var retriedHash = false
    }

    private var batch: Batch?
    private var current: Current?
    /// file UUID по индексу: тот же UUID при повторном предложении после обрыва.
    private var fileIDs: [Int: String] = [:]
    /// Считается sha256 файла с этим индексом (второй раз не запускать).
    private var hashingIndex: Int?
    /// Предложенный ПК и ещё не законченный файл: его недокачанное на ПК надо убрать при отмене.
    private var offered: (file: String, sha: String, size: Int)?
    /// Отменили без связи — сказать ПК после переподключения (`file-cancel` с `sha256` и `size`).
    private var pendingCancels: [(file: String, sha: String, size: Int)] = []
    /// Прогресс — не чаще 10 раз в секунду.
    private var lastReport: TimeInterval = 0
    private let hashQueue = DispatchQueue(label: "com.mruzhynskyi.macutils.link.files.hash", qos: .utility)

    init(client: LinkClient) { self.client = client }

    /// Журнал MU Link (`LinkClient.log`).
    private func log(_ text: String) { client.fileLog(text) }

    /// Идёт пакет.
    package var isBusy: Bool { client.queue.sync { batch != nil } }

    /// Отправить пакет. false — уже идёт другой (сначала дождаться или отменить). События — на главной очереди.
    /// `drag` — брошено в окно MU Stream в этом перетаскивании: ПК с `files-drop` сразу запоминает папку под курсором для
    /// пакета (§7.2). nil — полка, вкладка «ПК»: в «С Mac». `batch` — номер пакета, уже привязанного к папке под курсором
    /// (`LinkClient.bindDropTarget`, сразу после броска — до сбора файлов и вопроса «больше 2 ГБ»); nil — новый.
    @discardableResult
    package func send(_ items: [Item], batch preset: String? = nil, drag: String? = nil, onEvent: @escaping @Sendable (Event) -> Void) -> Bool {
        let main: (Event) -> Void = { e in DispatchQueue.main.async { onEvent(e) } }
        return queue.sync {
            guard batch == nil else { return false }
            guard !items.isEmpty else { main(.finished(.done(names: [], skipped: []))); return true }
            let id = preset ?? UUID().uuidString.lowercased()
            batch = Batch(id: id, items: items, onEvent: main)
            fileIDs = [:]
            // Сразу, до sha256 первого файла: курсор за это время уйдёт.
            if let drag {
                client.requestTarget(batch: id, drag: drag) { [weak self] target in
                    guard let self, self.batch?.id == id, let target else { return }
                    self.batch?.onEvent(.target(target))
                }
            }
            log("файлы на ПК: \(items.count) шт., \(items.reduce(0) { $0 + $1.size }) байт")
            queue.async { self.startFile() }
            return true
        }
    }

    /// Отменить пакет: ПК удаляет недокачанное.
    package func cancel() {
        queue.async { self.finish(.cancelled, tellPC: "cancelled") }
    }

    // MARK: - Связь (вызывает LinkClient на своей очереди)

    func linkUp() {
        // Отменённое без связи — убрать недокачанное на ПК (по ключу sha256 + size).
        for c in pendingCancels { client.sendFileMessage(.fileCancel(file: c.file, reason: "cancelled", sha256: c.sha, size: c.size)) }
        if !pendingCancels.isEmpty { log("файлы на ПК: отменённое без связи — убрать недокачанное (\(pendingCancels.count))") }
        pendingCancels = []
        guard batch != nil else { return }
        current = nil
        startFile()
    }

    func linkDown() {
        guard batch != nil else { return }
        try? current?.handle?.close()
        current = nil
        batch?.onEvent(.waiting)
    }

    /// Пары больше нет (отвязали, связали с другим ПК) или клиент остановлен — пакет не ждёт.
    func abort(_ reason: String) {
        // Пары больше нет — отложенные отмены другому ПК не нужны.
        pendingCancels = []
        guard batch != nil else { return }
        finish(.failed(reason), tellPC: nil)
    }

    func received(_ message: LinkMessage) {
        guard var cur = current, batch != nil else { return }
        switch message {
        case let .fileAccept(file, offset, _, target) where file == cur.fileID:
            let item = batch!.items[batch!.index]
            guard offset <= item.size, let handle = try? FileHandle(forReadingFrom: item.url) else {
                return failFile("read")
            }
            do { try handle.seek(toOffset: UInt64(offset)) } catch { try? handle.close(); return failFile("read") }
            cur.accepted = true
            cur.handle = handle
            if let target { batch!.onEvent(.target(target)) }
            cur.next = offset
            cur.acked = offset
            current = cur
            if offset > 0 { log("файлы на ПК: докачка \(LinkFileReceiver.logName(item.name)) с \(offset) байт") }
            report()
            pump()
        case let .fileAck(file, offset) where file == cur.fileID:
            cur.acked = max(cur.acked, offset)
            current = cur
            pump()
        case let .fileDone(file, name) where file == cur.fileID:
            let item = batch!.items[batch!.index]
            try? cur.handle?.close()
            current = nil
            offered = nil
            batch!.names.append(name ?? item.name)
            nextFile(after: item)
        case let .fileCancel(file, reason, _, _) where file == cur.fileID:
            try? cur.handle?.close()
            current = nil
            offered = nil  // ПК сам убрал недокачанное
            let item = batch!.items[batch!.index]
            switch reason {
            case "bad-name":
                // ПК не может так назвать файл — остальные шлём.
                batch!.skipped.append(item.name)
                nextFile(after: item)
            case "bad-hash" where !cur.retriedHash:
                // Файл поменялся, пока шёл? Считаем заново и шлём ещё раз с начала.
                batch!.hashes[batch!.index] = nil
                fileIDs[batch!.index] = nil
                startFile(retriedHash: true)
            default:
                finish(.failed(reason.isEmpty ? "io" : reason), tellPC: nil)
            }
        default:
            break
        }
    }

    // MARK: - Ход пакета

    private func startFile(retriedHash: Bool = false) {
        guard let b = batch, !b.cancelled, current == nil else { return }
        guard client.filesReady else { b.onEvent(.waiting); return }
        guard client.filesSupported else { return finish(.unsupported, tellPC: nil) }
        let index = b.index
        let item = b.items[index]
        guard let sha = b.hashes[index] else {
            guard hashingIndex != index else { return }
            hashingIndex = index
            b.onEvent(.preparing(index: index))
            let url = item.url, size = item.size, batchID = b.id
            hashQueue.async { [weak self] in
                // Ровно `size` байт: файл, выросший после броска, уходит таким, каким его бросили.
                let sha = LinkFile.sha256Hex(of: url, limit: size) { self?.isCancelled ?? true }
                self?.queue.async {
                    guard let self else { return }
                    if self.hashingIndex == index { self.hashingIndex = nil }
                    // Тот же пакет (а не только тот же номер файла): отменили и сразу бросили новый — чужой хеш не берём.
                    guard self.batch?.id == batchID, self.batch?.index == index, self.batch?.cancelled == false else { return }
                    guard let sha else { return self.failFile("read") }
                    self.batch?.hashes[index] = sha
                    self.startFile(retriedHash: retriedHash)
                }
            }
            return
        }
        let fileID = fileIDs[index] ?? UUID().uuidString.lowercased()
        fileIDs[index] = fileID
        current = Current(fileID: fileID, sha: sha, generation: client.linkGeneration, retriedHash: retriedHash)
        offered = (fileID, sha, item.size)
        let remaining = b.items[index...].reduce(0) { $0 + $1.size }
        client.sendFileMessage(.fileOffer(file: fileID, name: item.name, size: item.size, sha256: sha, mime: nil,
                                          batch: b.id, batchSize: remaining))
        report()
    }

    private var isCancelled: Bool { queue.sync { batch?.cancelled ?? true } }

    /// Следующий кусок, если можно: принят, не отправляется, в полёте < 16 МиБ, связь та же. «Беречь стрим» (§7.4):
    /// при пределе скорости кусок ждёт своей очереди (`paced` — уже дождался).
    private func pump(paced: Bool = false) {
        guard var cur = current, cur.accepted, !cur.sending, let b = batch, !b.cancelled else { return }
        let item = b.items[b.index]
        guard cur.next < item.size, cur.next - cur.acked < LinkFile.window, cur.generation == client.linkGeneration else { return }
        if !paced {
            let wait = client.paceDelay(bytes: min(LinkChunk.maxData, item.size - cur.next))
            if wait > 0 {
                cur.sending = true
                current = cur
                let fileID = cur.fileID
                queue.asyncAfter(deadline: .now() + wait) { [weak self] in
                    guard let self, self.current?.fileID == fileID else { return }
                    self.current?.sending = false
                    self.pump(paced: true)
                }
                return
            }
        }
        // Не больше `size`: файл мог вырасти после броска — уходит ровно то, что предложили.
        guard let data = try? cur.handle?.read(upToCount: min(LinkChunk.maxData, item.size - cur.next)), !data.isEmpty else {
            return failFile("read")
        }
        guard let uuid = UUID(uuidString: cur.fileID) else { return failFile("read") }
        let chunk = LinkChunk(kind: .file, transfer: uuid, offset: UInt64(cur.next), data: data)
        cur.next += data.count
        cur.sending = true
        current = cur
        let fileID = cur.fileID
        client.sendFileChunk(chunk.encoded, generation: cur.generation) { [weak self] in
            guard let self, self.current?.fileID == fileID else { return }
            self.current?.sending = false
            self.report()
            self.pump()
        }
    }

    private func nextFile(after item: Item) {
        guard var b = batch else { return }
        b.doneBytes += item.size
        b.index += 1
        batch = b
        report(force: true)
        if b.index >= b.items.count {
            log("файлы на ПК: готово, \(b.names.count) шт.")
            return finish(.done(names: b.names, skipped: b.skipped), tellPC: nil)
        }
        startFile()
    }

    private func failFile(_ reason: String) {
        finish(.failed(reason), tellPC: "cancelled")
    }

    private func report(force: Bool = false) {
        guard let b = batch else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastReport >= 0.1 else { return }
        lastReport = now
        let total = b.items.reduce(0) { $0 + $1.size }
        let inFile = current.map { min($0.next, b.items[b.index].size) } ?? 0
        b.onEvent(.progress(bytes: b.doneBytes + inFile, total: total, index: b.index))
    }

    private func finish(_ result: Result, tellPC reason: String?) {
        guard var b = batch else { return }
        b.cancelled = true
        if let reason, let o = offered {
            if client.filesReady, current != nil {
                client.sendFileMessage(.fileCancel(file: o.file, reason: reason, sha256: o.sha, size: o.size))
            } else {
                // Связи нет — ПК не узнает; скажем после переподключения, чтобы недокачанное не осталось на Рабочем столе.
                pendingCancels.append(o)
            }
        }
        offered = nil
        try? current?.handle?.close()
        current = nil
        batch = nil
        fileIDs = [:]
        hashingIndex = nil
        if case .failed(let why) = result { log("файлы на ПК: не вышло (\(why))") }
        b.onEvent(.finished(result))
    }
}
