import CoreServices
import Foundation

/// Имена файлов с ПК для macOS (§7.3): путь пакета через «/» → безопасные сегменты внутри папки приёма.
package enum LinkIncomingName {
    /// Сегмент длиннее этого (байт UTF-8, предел APFS) укорачивается с сохранением расширения.
    package static let maxSegmentBytes = 255
    package static let maxName = 1024
    package static let partSuffix = ".mu-part"

    /// Имя из `file-offer` → сегменты, или nil (`bad-name`): пустое, абсолютное, с `.`/`..`/пустыми сегментами, длиннее 1024.
    package static func segments(_ name: String) -> [String]? {
        let nfc = name.precomposedStringWithCanonicalMapping
        guard !nfc.isEmpty, nfc.count <= maxName, !nfc.hasPrefix("/"), !nfc.hasPrefix("\\") else { return nil }
        // «C:», «C:/…», «C:\\…» — диск Windows; «a:b» — просто двоеточие в имени (станет «a_b»).
        let chars = Array(nfc.prefix(3))
        if chars.count >= 2, chars[1] == ":", chars[0].isASCII, chars[0].isLetter, chars.count == 2 || chars[2] == "/" || chars[2] == "\\" {
            return nil
        }
        let raw = nfc.components(separatedBy: "/")
        guard !raw.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        let out = raw.map(cleanSegment)
        guard !out.contains(where: { $0 == nil }) else { return nil }
        return out.compactMap { $0 }
    }

    /// Один сегмент: `:` и управляющие → «_», не длиннее 255 байт UTF-8 (с расширением). nil — пусто после очистки.
    package static func cleanSegment(_ segment: String) -> String? {
        var s = String(String.UnicodeScalarView(segment.unicodeScalars.map { scalar in
            // Невидимые и направляющие (Cf: U+200B, U+202E…) — тоже: «отчёт‮fdp.app» не притворится PDF.
            scalar == ":" || scalar.value < 0x20 || scalar.value == 0x7F || scalar.properties.generalCategory == .format ? "_" : scalar
        }))
        guard !s.isEmpty, s != ".", s != ".." else { return nil }
        s = truncated(s, bytes: maxSegmentBytes)
        return s.isEmpty ? nil : s
    }

    /// Не длиннее `bytes` байт UTF-8, расширение (до 32 символов) сохраняется.
    package static func truncated(_ s: String, bytes: Int) -> String {
        guard s.utf8.count > bytes else { return s }
        let ext = (s as NSString).pathExtension
        let suffix = ext.isEmpty || ext.count >= 32 ? "" : "." + ext
        var stem = suffix.isEmpty ? s : String(s.dropLast(suffix.count))
        while stem.utf8.count + suffix.utf8.count > bytes, !stem.isEmpty { stem.removeLast() }
        return stem + suffix
    }

    /// Путь внутри `base`, или nil, если после разрешения он вне её.
    package static func inside(_ base: URL, _ segments: [String]) -> URL? {
        let root = base.standardizedFileURL
        var url = root
        for s in segments { url.appendPathComponent(s) }
        url = url.standardizedFileURL
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard url.path.hasPrefix(rootPath), url.path.count > rootPath.count else { return nil }
        return url
    }

    /// Свободное имя рядом: «отчёт.xlsx» занято → «отчёт (2).xlsx», «отчёт (3).xlsx»…
    package static func free(_ url: URL, exists: (URL) -> Bool) -> URL {
        guard exists(url) else { return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let stem = ext.isEmpty ? url.lastPathComponent : String(url.lastPathComponent.dropLast(ext.count + 1))
        for n in 2...10_000 {
            let name = truncated(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)", bytes: maxSegmentBytes)
            let candidate = dir.appendingPathComponent(name)
            if !exists(candidate) { return candidate }
        }
        return dir.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : "." + ext))
    }

    /// Временный файл рядом с целевым: «<имя>.mu-part», не длиннее 255 байт.
    package static func part(for target: URL) -> URL {
        let name = truncated(target.lastPathComponent, bytes: maxSegmentBytes - partSuffix.utf8.count) + partSuffix
        return target.deletingLastPathComponent().appendingPathComponent(name)
    }
}

/// Файлы ПК → Mac через MU Link (§7.3): зеркало приёма на ПК (§7.2). Один входящий файл за раз; недокачанное —
/// `<имя>.mu-part` рядом с целевым, находится по `sha256` + `size` (7 дней); место — до первого куска; sha256 в конце;
/// готовый файл — под свободным именем и с карантином (Gatekeeper проверит программы с ПК). Всё состояние — на очереди клиента.
package final class LinkFileReceiver: @unchecked Sendable {
    package struct Config: Sendable {
        /// Папка приёма (создаётся при первом файле); nil — не принимать (`io`).
        package var folder: @Sendable () -> URL?
        /// Приём включён в настройках Mac Utils; false — `disabled`.
        package var enabled: @Sendable () -> Bool
        /// Где хранить список недокачанного (JSON).
        package var stateURL: URL
        /// Свободно байт на томе папки (тесты подменяют).
        package var freeSpace: @Sendable (URL) -> Int64?
        package init(folder: @escaping @Sendable () -> URL?, enabled: @escaping @Sendable () -> Bool, stateURL: URL,
                     freeSpace: @escaping @Sendable (URL) -> Int64? = LinkFileReceiver.volumeFree) {
            self.folder = folder; self.enabled = enabled; self.stateURL = stateURL; self.freeSpace = freeSpace
        }
    }

    package enum Event: Equatable, Sendable {
        /// Начался файл пакета `batch`; `total` — байт в пакете (с первого предложения), `bytes` — уже получено.
        case progress(batch: String, name: String, bytes: Int, total: Int)
        /// Файл на месте.
        case fileDone(batch: String, url: URL)
        /// Пакет получен целиком.
        case finished(batch: String, urls: [URL])
        /// Связь пропала посреди файла — ждём ПК.
        case waiting(batch: String)
        /// ПК отменил или не вышло (`cancelled`, `bad-hash`, `io`, `no-space`…).
        case failed(batch: String, reason: String)
    }

    /// Запас места сверх пакета.
    package static let reserve: Int64 = 64 * 1024 * 1024
    package static let keepDays: TimeInterval = 7 * 24 * 3600

    private struct Partial: Codable, Equatable {
        var sha: String
        var size: Int
        var part: String
        var target: String
        var created: Date
        var key: String { "\(sha)-\(size)" }
    }

    private struct Batch {
        var id: String
        var total: Int
        var doneBytes = 0
        var urls: [URL] = []
    }

    /// Верхняя папка пакета (§7.3): «Фото» занято → «Фото (2)», одна на пакет; помнится для докачки (7 дней).
    private struct Top: Codable, Equatable {
        var batch: String
        var original: String
        var chosen: String
        var created: Date
    }

    private struct State: Codable {
        var partials: [Partial]
        var tops: [Top]?
    }

    private struct Current {
        var fileID: String
        var batch: String
        var sha: String
        var size: Int
        var name: String
        var part: URL
        var target: URL
        var handle: FileHandle?
        var got: Int
        var acked: Int
        var generation: Int
        var ackScheduled = false
        var finishing = false
    }

    private unowned let client: LinkClient
    private var queue: DispatchQueue { client.queue }
    private var config: Config?
    private var partials: [Partial] = []
    private var tops: [Top] = []
    /// Пакеты, отменённые на Mac или при выключенном приёме: их новые `file-offer` — тот же отказ (§7.3).
    private var refused: [(batch: String, reason: String)] = []
    private var batch: Batch?
    private var current: Current?
    private var sweepTimer: DispatchSourceTimer?
    private let hashQueue = DispatchQueue(label: "com.mruzhynskyi.macutils.link.files.in.hash", qos: .utility)
    /// События — на главной очереди.
    private var onEvent: (@Sendable (Event) -> Void)?
    private var lastReport: TimeInterval = 0
    private let now: @Sendable () -> Date

    init(client: LinkClient, now: @escaping @Sendable () -> Date = Date.init) { self.client = client; self.now = now }

    private func log(_ text: String) { client.fileLog(text) }

    /// Включить приём: папка, настройки, список недокачанного; уборка старше 7 дней — сразу и раз в час.
    package func configure(_ config: Config, onEvent: @escaping @Sendable (Event) -> Void) {
        queue.async { [self] in
            self.config = config
            self.onEvent = { e in DispatchQueue.main.async { onEvent(e) } }
            let data = try? Data(contentsOf: config.stateURL)
            let state = data.flatMap { try? JSONDecoder().decode(State.self, from: $0) }
            partials = state?.partials ?? data.flatMap { try? JSONDecoder().decode([Partial].self, from: $0) } ?? []
            tops = state?.tops ?? []
            sweep()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 3600, repeating: 3600)
            timer.setEventHandler { [weak self] in self?.sweep() }
            timer.resume()
            sweepTimer?.cancel()
            sweepTimer = timer
        }
    }

    /// Идёт входящий файл (тесты, интерфейс).
    package var isReceiving: Bool { queue.sync { current != nil } }

    /// «Отменить» в строке приёма (§7.3): текущий файл — `file-cancel` `cancelled`, недокачанное прочь; остальные файлы
    /// пакета ПК не предлагает, а предложит — тот же отказ. Пакет между файлами или в ожидании ПК — тоже отменяется.
    package func cancelIncoming() { queue.async { self.stopBatch("cancelled") } }

    private func stopBatch(_ reason: String) {
        if let cur = current {
            refuse(cur.batch, reason)
            abortCurrent(tell: reason, reason: reason, withKey: true)
        } else if let b = batch {
            refuse(b.id, reason)
            fail(b.id, reason)
        }
    }

    private func refuse(_ batchID: String, _ reason: String) {
        refused.removeAll { $0.batch == batchID }
        refused.append((batchID, reason))
        if refused.count > 50 { refused.removeFirst(refused.count - 50) }
    }

    package static let volumeFree: @Sendable (URL) -> Int64? = { url in
        (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    // MARK: - Сообщения (вызывает LinkClient на своей очереди)

    /// Этот `file` — входящий (сообщения о нём — приёмнику, а не отправке).
    func owns(_ fileID: String) -> Bool { current?.fileID == fileID }

    func offer(file fileID: String, name: String, size: Int, sha256: String, batch batchID: String?, batchSize: Int?) {
        let sha = sha256.lowercased()
        func cancel(_ reason: String) { client.sendFileMessage(.fileCancel(file: fileID, reason: reason)) }
        guard let config else { return cancel("disabled") }
        guard config.enabled() else { return cancel("disabled") }
        if let batchID, let r = refused.last(where: { $0.batch == batchID }) { return cancel(r.reason) }
        // Один входящий файл за раз: другой ещё идёт по этому подключению — ПК предложит позже.
        if let cur = current, cur.fileID != fileID, cur.generation == client.linkGeneration { return cancel("busy") }
        if let cur = current { try? cur.handle?.close(); current = nil }
        guard size >= 0, sha.count == 64, UUID(uuidString: fileID) != nil else { return cancel("bad-name") }
        guard let segments = LinkIncomingName.segments(name) else { return cancel("bad-name") }
        guard let folder = config.folder() else { return cancel("io") }
        let batchKey = batchID ?? fileID
        sweep()
        // Недокачанное с тем же ключом — докачка туда же.
        var target: URL
        var part: URL
        var offset = 0
        if let p = partials.first(where: { $0.sha == sha && $0.size == size }),
           let have = Self.fileSize(URL(fileURLWithPath: p.part)), have <= size {
            target = URL(fileURLWithPath: p.target)
            part = URL(fileURLWithPath: p.part)
            offset = have
        } else {
            partials.removeAll { $0.sha == sha && $0.size == size }
            // Файл в папке — в новую верхнюю папку пакета: в существующую «Фото» пакет не пишет.
            var segs = segments
            if segs.count > 1 { segs[0] = topName(batch: batchKey, original: segs[0], in: folder) }
            guard let t = LinkIncomingName.inside(folder, segs) else { return cancel("bad-name") }
            target = t
            // У двух разных недокачанных с одним именем — разные `.mu-part`.
            part = LinkIncomingName.free(LinkIncomingName.part(for: t)) { url in FileManager.default.fileExists(atPath: url.path) }
        }
        // Место — по большему из `batchSize` и `size`: `batchSize` меньше размера файла запас не уменьшает.
        let need = Int64(max(0, max(batchSize ?? size, size) - offset)) + Self.reserve
        let dir = part.deletingLastPathComponent()
        let created = !FileManager.default.fileExists(atPath: dir.path)
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
            return cancel("io")
        }
        if created { quarantineFolders(from: dir, in: folder) }
        if let free = config.freeSpace(folder), free < need { return cancel("no-space") }
        if offset == 0 {
            guard FileManager.default.createFile(atPath: part.path, contents: nil) else { return cancel("io") }
        }
        guard let handle = try? FileHandle(forWritingTo: part) else { return cancel("io") }
        do { try handle.truncate(atOffset: UInt64(offset)); try handle.seek(toOffset: UInt64(offset)) } catch { try? handle.close(); return cancel("io") }
        if !partials.contains(where: { $0.sha == sha && $0.size == size }) {
            partials.append(Partial(sha: sha, size: size, part: part.path, target: target.path, created: now()))
            save()
        }
        // Пакет: всего = уже получено + `batchSize` этого предложения (ПК мог пропустить файл с `bad-name`).
        if batch?.id != batchKey { batch = Batch(id: batchKey, total: 0) }
        let done = batch?.doneBytes ?? 0
        batch?.total = done + max(batchSize ?? size, size)
        current = Current(fileID: fileID, batch: batchKey, sha: sha, size: size, name: name, part: part, target: target, handle: handle,
                          got: offset, acked: offset, generation: client.linkGeneration)
        if offset > 0 { log("файлы с ПК: докачка \(Self.logName(name)) с \(offset) байт") } else { log("файлы с ПК: \(Self.logName(name)), \(size) байт") }
        client.sendFileMessage(.fileAccept(file: fileID, offset: offset, name: relativeName(target, in: folder)))
        report(force: true)
        if offset == size { finishFile() }
    }

    /// Кусок вида 1 от ПК: по порядку, без пропусков.
    func chunk(_ chunk: LinkChunk) {
        guard var cur = current, !cur.finishing, chunk.transfer.uuidString.lowercased() == cur.fileID.lowercased() else { return }
        // Приём выключили посреди файла — стоп на весь пакет (§7.3).
        if config?.enabled() == false { return stopBatch("disabled") }
        // Больше, чем предложено, — обрыв (`io`), недокачанное прочь.
        guard chunk.offset == UInt64(cur.got), cur.got + chunk.data.count <= cur.size, let handle = cur.handle else {
            return abortCurrent(tell: "io", reason: "io")
        }
        do { try handle.write(contentsOf: chunk.data) } catch { return abortCurrent(tell: "io", reason: "io") }
        cur.got += chunk.data.count
        current = cur
        report()
        if cur.got == cur.size { return finishFile() }
        if cur.got - cur.acked >= LinkFile.ackEvery { scheduleAck() }
    }

    func cancelled(file fileID: String, reason: String, sha256: String?, size: Int?) {
        if let cur = current, cur.fileID == fileID {
            try? cur.handle?.close()
            current = nil
            dropPartial(sha: cur.sha, size: cur.size)
            fail(cur.batch, reason.isEmpty ? "cancelled" : reason)
        }
        // Отменили без связи — недокачанное по ключу, даже если в этом подключении файл не шёл. Текущий другой файл с тем
        // же содержимым не трогаем: его `.mu-part` — свой.
        if let sha256, let size { dropPartial(sha: sha256.lowercased(), size: size, keep: current?.part) }
    }

    func linkDown() {
        guard let cur = current else { return }
        try? cur.handle?.close()
        current = nil
        if !cur.finishing { onEvent?(.waiting(batch: cur.batch)) }
    }

    /// Пары больше нет: ждать нечего, недокачанное убирается по сроку.
    func abort() {
        guard let cur = current else { return }
        try? cur.handle?.close()
        current = nil
        fail(cur.batch, "not-paired")
    }

    // MARK: - Ход файла

    /// `file-ack` о записанном. «Беречь стрим» (§7.4): подтверждение может подождать — ПК не шлёт больше 16 МиБ без него.
    private func scheduleAck() {
        guard var cur = current, !cur.ackScheduled else { return }
        let wait = client.paceDelay(bytes: cur.got - cur.acked)
        guard wait > 0 else { return sendAck() }
        cur.ackScheduled = true
        current = cur
        let fileID = cur.fileID
        queue.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.current?.fileID == fileID else { return }
            self.current?.ackScheduled = false
            self.sendAck()
        }
    }

    private func sendAck() {
        guard var cur = current, cur.got > cur.acked else { return }
        cur.acked = cur.got
        current = cur
        client.sendFileMessage(.fileAck(file: cur.fileID, offset: cur.got))
    }

    /// Всё пришло: sha256 всего файла (на своей очереди), затем свободное имя, карантин и `file-done`.
    private func finishFile() {
        guard var cur = current else { return }
        cur.finishing = true
        try? cur.handle?.close()
        cur.handle = nil
        current = cur
        if cur.got > cur.acked { client.sendFileMessage(.fileAck(file: cur.fileID, offset: cur.got)); current?.acked = cur.got }
        let part = cur.part, size = cur.size, fileID = cur.fileID
        hashQueue.async { [weak self] in
            let sha = LinkFile.sha256Hex(of: part, limit: size)
            self?.queue.async { self?.hashed(fileID: fileID, sha: sha) }
        }
    }

    private func hashed(fileID: String, sha: String?) {
        guard let cur = current, cur.fileID == fileID, cur.finishing else { return }
        current = nil
        guard sha == cur.sha else {
            try? FileManager.default.removeItem(at: cur.part)
            dropPartial(sha: cur.sha, size: cur.size)
            log("файлы с ПК: sha256 \(Self.logName(cur.name)) не сошёлся")
            // ПК шлёт файл с начала один раз (§7.3); пакет на Mac не закрываем.
            return client.sendFileMessage(.fileCancel(file: fileID, reason: "bad-hash"))
        }
        let fm = FileManager.default
        // Карантин — ещё на `.mu-part` (переезжает с файлом). Не записался — в журнал; программу без карантина не берём:
        // Gatekeeper её перед запуском не проверил бы (аудит F17).
        if !Self.markQuarantine(cur.part) {
            log("файлы с ПК: карантин не записан, \(Self.logName(cur.name))")
            if Self.isExecutable(cur.name) {
                try? fm.removeItem(at: cur.part)
                dropPartial(sha: cur.sha, size: cur.size)
                client.sendFileMessage(.fileCancel(file: fileID, reason: "io"))
                return fail(cur.batch, "quarantine")
            }
        }
        let final = LinkIncomingName.free(cur.target) { fm.fileExists(atPath: $0.path) }
        do { try fm.moveItem(at: cur.part, to: final) } catch {
            dropPartial(sha: cur.sha, size: cur.size)
            try? fm.removeItem(at: cur.part)
            client.sendFileMessage(.fileCancel(file: fileID, reason: "io"))
            return fail(cur.batch, "io")
        }
        Self.quarantine(final)
        dropPartial(sha: cur.sha, size: cur.size, removeFile: false)
        let folder = config?.folder()
        client.sendFileMessage(.fileDone(file: fileID, name: folder.map { relativeName(final, in: $0) } ?? final.lastPathComponent))
        log("файлы с ПК: \(Self.logName(final.lastPathComponent)) на месте")
        guard var b = batch, b.id == cur.batch else { return }
        b.doneBytes += cur.size
        b.urls.append(final)
        batch = b
        onEvent?(.fileDone(batch: b.id, url: final))
        // Последний файл пакета: `batchSize` его предложения равен его размеру.
        if b.doneBytes >= b.total {
            batch = nil
            onEvent?(.finished(batch: b.id, urls: b.urls))
        } else {
            report(force: true)
        }
    }

    private func abortCurrent(tell reason: String, reason failReason: String, withKey: Bool = false) {
        guard let cur = current else { return }
        try? cur.handle?.close()
        current = nil
        try? FileManager.default.removeItem(at: cur.part)
        dropPartial(sha: cur.sha, size: cur.size)
        client.sendFileMessage(.fileCancel(file: cur.fileID, reason: reason, sha256: withKey ? cur.sha : nil, size: withKey ? cur.size : nil))
        fail(cur.batch, failReason)
    }

    /// Имя верхней папки пакета: уже выбранное или свободное рядом («Фото (2)»).
    private func topName(batch batchID: String, original: String, in folder: URL) -> String {
        if let t = tops.first(where: { $0.batch == batchID && $0.original == original }) { return t.chosen }
        let fm = FileManager.default
        let chosen = LinkIncomingName.free(folder.appendingPathComponent(original)) { fm.fileExists(atPath: $0.path) }.lastPathComponent
        tops.append(Top(batch: batchID, original: original, chosen: chosen, created: now()))
        save()
        return chosen
    }

    /// Карантин и на созданные папки пакета (от `dir` вверх до папки приёма, её саму не трогаем).
    private func quarantineFolders(from dir: URL, in folder: URL) {
        let root = folder.standardizedFileURL.path
        var url = dir.standardizedFileURL
        while url.path.hasPrefix(root + "/") {
            Self.quarantine(url)
            url = url.deletingLastPathComponent()
        }
    }

    private func fail(_ batchID: String, _ reason: String) {
        if batch?.id == batchID { batch = nil }
        log("файлы с ПК: не вышло (\(reason))")
        onEvent?(.failed(batch: batchID, reason: reason))
    }

    private func report(force: Bool = false) {
        guard let cur = current, let b = batch, b.id == cur.batch else { return }
        let t = ProcessInfo.processInfo.systemUptime
        guard force || t - lastReport >= 0.1 else { return }
        lastReport = t
        onEvent?(.progress(batch: b.id, name: cur.target.lastPathComponent, bytes: b.doneBytes + cur.got, total: b.total))
    }

    // MARK: - Недокачанное

    private func dropPartial(sha: String, size: Int, removeFile: Bool = true, keep: URL? = nil) {
        let match: (Partial) -> Bool = { $0.sha == sha && $0.size == size && $0.part != keep?.path }
        let gone = partials.filter(match)
        guard !gone.isEmpty else { return }
        if removeFile { for p in gone { try? FileManager.default.removeItem(atPath: p.part) } }
        partials.removeAll(where: match)
        save()
    }

    /// Старше 7 дней и без файла — прочь (кроме того, что пишется сейчас).
    private func sweep() {
        let limit = now().addingTimeInterval(-Self.keepDays)
        let before = partials.count
        partials.removeAll { p in
            if let cur = current, cur.sha == p.sha, cur.size == p.size { return false }
            if p.created < limit { try? FileManager.default.removeItem(atPath: p.part); return true }
            return !FileManager.default.fileExists(atPath: p.part)
        }
        let topsBefore = tops.count
        tops.removeAll { $0.created < limit }
        if partials.count != before || tops.count != topsBefore { save() }
    }

    private func save() {
        guard let url = config?.stateURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(State(partials: partials, tops: tops)).write(to: url, options: .atomic)
    }

    private func relativeName(_ url: URL, in folder: URL) -> String {
        let root = folder.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : url.lastPathComponent
    }

    private static func fileSize(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size].flatMap { ($0 as? NSNumber)?.intValue }
    }

    /// Карантин «другая загрузка» от Mac Utils: Gatekeeper проверит программу с ПК перед первым запуском.
    package static func quarantine(_ url: URL) { _ = markQuarantine(url) }

    /// Записать карантин; false — не вышло (том без xattr, права). Подменяется в тестах.
    package static var markQuarantine: @Sendable (URL) -> Bool = { url in
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "Mac Utils",
                                       kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
        var u = url
        do { try u.setResourceValues(values); return true } catch { return false }
    }

    /// Что Mac может запустить двойным щелчком или из Терминала (любая часть пути: файл внутри «X.app/…» — тоже).
    package static func isExecutable(_ relativeName: String) -> Bool {
        let kinds: Set<String> = ["app", "command", "sh", "bash", "zsh", "csh", "tool", "terminal", "pkg", "mpkg", "dmg",
                                  "workflow", "action", "scpt", "scptd", "applescript", "jar", "prefpane", "kext", "plugin",
                                  "bundle", "dylib", "osax", "saver", "webloc", "inetloc", "fileloc", "py", "pl", "rb"]
        return relativeName.split(separator: "/").contains { kinds.contains(URL(fileURLWithPath: String($0)).pathExtension.lowercased()) }
    }

    /// Имя файла для журнала: только расширение («*.pdf») — имена с ПК в журнал Mac не попадают (аудит F16).
    package static func logName(_ name: String) -> String {
        let ext = URL(fileURLWithPath: String(name.split(separator: "/").last ?? "")).pathExtension.lowercased()
        guard !ext.isEmpty, ext.count <= 10, ext.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII })
        else { return "«*»" }
        return "«*.\(ext)»"
    }
}
