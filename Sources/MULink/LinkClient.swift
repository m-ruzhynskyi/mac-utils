import Combine
import Foundation
import MUCore

/// Клиент MU Link на Mac: подключается к ПК (сам Mac ничего не слушает), сопряжение кодом, пульс, `status`, повторы.
/// Сеть и состояние — на своей очереди; `@Published` меняются на главной.
package final class LinkClient: ObservableObject, @unchecked Sendable {
    /// Почему нет связи.
    package enum Reason: Equatable, Sendable {
        /// ПК не отвечает (выключен, нет света, Share не запущен, Tailscale не подключён).
        case unreachable(String?)
        /// По адресу отвечает ПК с другим ключом.
        case otherPC
        /// ПК не знает этот Mac (там забыли пару или переустановили Share) — нужно связать заново.
        case forgotten
        /// ПК новее и старую версию Mac Utils не пускает (`update-required`).
        case updateMac
        /// Ошибка протокола или подписи.
        case protocolError(String)

        package var text: String {
            switch self {
            // Причину сети (отказ, тайм-аут) пишем в журнал; человеку — что проверить.
            case .unreachable: return L("%@ на ПК не отвечает: брандмауэр или Norton", PCAppName.current)
            case .otherPC: return L("По этому адресу другой ПК")
            case .forgotten: return L("ПК не знает этот Mac — свяжите заново")
            case .updateMac: return L("ПК не пускает эту версию — обновите Mac Utils")
            case .protocolError(let message): return L("Ошибка связи: %@", message)
            }
        }

        /// Повторять ли сами: «другой ПК» тоже повторяем (адрес мог временно занять другой узел), «забыли» — нет.
        var retries: Bool { if case .forgotten = self { return false }; return true }
    }

    package enum State: Equatable, Sendable {
        case notPaired
        case pairing
        case connecting(attempt: Int)
        /// На связи; отклик `ping → pong`, мс (nil — ещё не измерен).
        case online(pingMs: Int?)
        case offline(Reason, retryIn: TimeInterval?)

        package var text: String {
            switch self {
            case .notPaired: return L("Нет пары")
            case .pairing: return L("Связываю…")
            case .connecting: return L("Подключаюсь…")
            case .online(let ms): return ms.map { L("На связи · %lld мс", $0) } ?? L("На связи")
            case .offline(let reason, _): return reason.text
            }
        }
    }

    /// Итог сопряжения для окна настроек.
    package enum PairOutcome: Equatable, Sendable {
        case paired(pcName: String)
        case badCode(attemptsLeft: Int?)
        /// Пятая неверная попытка: код на ПК сгорел, нужен новый.
        case codeBurned
        case closed
        /// ПК новее и просит обновить Mac Utils (`update-required` — отказ старой стороне).
        case updateMac
        case failed(Reason)
        /// Mac не начал сопряжение: адрес не Tailscale или Tailscale выключен (аудит F1) — причина для человека.
        case refused(String)

        package var text: String {
            switch self {
            case .paired(let name): return L("Связано с «%@»", name)
            case .refused(let why): return why
            case .badCode(let left): return left.map { L("Неверный код, осталось попыток: %lld", $0) } ?? L("Неверный код")
            case .codeBurned: return L("Код сгорел после 5 неверных попыток. На ПК снова откройте «Связать с Mac» — появится новый код")
            case .closed: return L("На ПК не открыто «Связать с Mac» или код истёк")
            case .updateMac: return L("Обновите Mac Utils, чтобы связать")
            case .failed(let reason): return reason.text
            }
        }
    }

    /// Итог команды (`lock`).
    package enum CommandResult: Equatable, Sendable {
        case done
        case failed(String)
        /// ПК не ответил за 3 с.
        case noAnswer
        case notConnected
        case unsupported
        /// Картинку в буфер ПК вытеснил снимок новее (§6.2).
        case superseded

        package var text: String {
            switch self {
            case .done: return L("Готово")
            case .failed(let why): return L("ПК не выполнил команду (%@)", why)
            case .noAnswer: return L("ПК не подтвердил")
            case .notConnected: return L("Нет связи с ПК")
            case .unsupported: return L("%@ на ПК этого не умеет — обновите его", PCAppName.current)
            case .superseded: return L("Заменено новым снимком")
            }
        }

        /// Что сказать, если снимок не попал в буфер ПК (в буфере Mac он есть всегда). nil — попал.
        package var clipImageProblem: String? {
            switch self {
            case .done: return nil
            // Вытеснен новым снимком: в буфере Mac уже новый, а на ПК уходит он же — говорить нечего.
            case .superseded: return nil
            case .notConnected: return L("Нет связи с ПК — снимок только в буфере Mac")
            case .noAnswer: return L("ПК не подтвердил снимок — он только в буфере Mac")
            case .unsupported: return L("%@ на ПК не принимает снимки — обновите его. Снимок в буфере Mac", PCAppName.current)
            case .failed("too-large"): return L("Снимок слишком большой для буфера ПК — он только в буфере Mac")
            case .failed("clipboard-busy"): return L("Буфер ПК занят другой программой — снимок только в буфере Mac")
            case .failed(let why): return L("Снимок не попал в буфер ПК (%@) — он в буфере Mac", why)
            }
        }
    }

    @Published package private(set) var state: State = .notPaired
    @Published package private(set) var status: LinkStatus?
    @Published package private(set) var pair: LinkPair?
    /// Что умеет ПК на связи (`caps` из его hello); пусто — нет связи.
    @Published package private(set) var capabilities: [String] = []

    /// Можно ли сейчас положить картинку в буфер ПК: на связи и ПК умеет `clip-image`.
    /// Можно ли отправлять файлы: на связи и ПК умеет `files` (§7).
    package var canSendFiles: Bool {
        if case .online = state { return capabilities.contains(LinkWire.Cap.files) }
        return false
    }

    /// ПК умеет класть брошенные файлы в папку под курсором (§7.2).
    package var canDropToCursor: Bool {
        if case .online = state { return capabilities.contains(LinkWire.Cap.filesDrop) }
        return false
    }

    package var canSendClipImage: Bool {
        if case .online = state { return capabilities.contains(LinkWire.Cap.clipImage) }
        return false
    }

    package let signer: LinkSigner
    /// Имя приложения ПК идёт в тексты Mac (`PCAppName`) только от первого ПК: тексты буфера, файлов и ссылок — про него.
    private let reportsAppName: Bool
    package let appVersion: String
    package let macName: String
    private let storage: LinkPairStorage
    private let retryDelays: [TimeInterval]
    private let pingInterval: TimeInterval
    private let silenceTimeout: TimeInterval
    private let handshakeTimeout: TimeInterval
    /// Порт ПК (в самопроверке и тестах — порт двойника).
    private let port: UInt16
    private let log: (String) -> Void
    /// Очередь клиента: всё состояние — только на ней (и отправка файлов, `LinkFileSender`).
    let queue = DispatchQueue(label: "com.mruzhynskyi.macutils.link.client")
    /// Файлы Mac → ПК (§7): один пакет за раз, докачка после переподключения.
    package private(set) lazy var files = LinkFileSender(client: self)
    /// Файлы ПК → Mac (§7.3): приём в папку из настроек, докачка после переподключения.
    package private(set) lazy var incoming = LinkFileReceiver(client: self)
    /// «Беречь стрим» (§7.4): общий предел скорости файлов в обе стороны. Только на `queue`.
    private var pacer = LinkFilePacer()
    /// Ждущие ответа пробы «куда ляжет файл» (§7.2): id → готово.
    private var targetProbes: [String: (LinkDropTarget?) -> Void] = [:]

    // Всё ниже — только на `queue`.
    private var running = false
    private var connection: LinkConnection?
    private var generation = 0
    private var attempt = 0
    private var retryTimer: DispatchWorkItem?
    private var pingTimer: DispatchSourceTimer?
    private var handshakeTimer: DispatchWorkItem?
    private var lastSeen = Date()
    private var pings: [String: Date] = [:]
    private var pendingPair: (host: String, code: String, done: (PairOutcome) -> Void)?
    /// Сеть для проверки адреса перед сопряжением (только Tailscale, аудит F1); nil — любой адрес (тесты и самопроверка
    /// на loopback).
    private let pairingNetwork: LinkTailscale.Env?
    private var phase = Phase.idle
    private var lastError: LinkMessage?
    private var qState: State = .notPaired
    private var pcCaps: [String] = []
    private var commands: [String: (timer: DispatchWorkItem, done: (CommandResult) -> Void)] = [:]
    /// Картинка в буфер ПК: в пути всегда одна — последняя по `takenAt`. После обрыва ждёт переподключения
    /// (один повтор, пока снимку < 30 с). Ответ (`done`) каждая получает ровно один раз.
    private struct ClipJob { var serial: Int; var png: Data; var width: Int; var height: Int; var takenAt: Date; var retried: Bool; var done: (CommandResult) -> Void }
    private var clip: ClipJob?
    // Общий буфер (§6.4).
    /// Текст буфера с ПК: записать в буфер Mac; ответ — nil (записано) или код для `ack`. Вызывается на очереди клиента.
    package var onClipText: (@Sendable (String, @escaping @Sendable (String?) -> Void) -> Void)?
    /// Картинка буфера с ПК (PNG, sha256 и подпись проверены): записать; ответ — как у текста.
    package var onClipImage: (@Sendable (Data, @escaping @Sendable (String?) -> Void) -> Void)?
    private var clipSyncWanted: (on: Bool, secrets: Bool) = (false, false)
    private var incomingClip: (id: String, transfer: UUID, size: Int, sha256: String, data: Data)?
    /// id команды `clip-image`, пока картинка идёт по текущему соединению (куски или ожидание `ack`); nil — ждёт переподключения.
    private var clipCommand: String?
    private var clipExpiry: DispatchWorkItem?
    private var clipSerial = 0
    private let commandTimeout: TimeInterval
    private let clipAckTimeout: TimeInterval
    private let clipRetryWindow: TimeInterval

    private enum Phase { case idle, waitHello(nonce: String), waitPaired(pc: LinkHello, nonce: String), waitReady(pc: LinkHello), ready }

    package init(signer: LinkSigner, storage: LinkPairStorage, appVersion: String, macName: String,
                 port: UInt16 = LinkWire.port, retryDelays: [TimeInterval] = LinkWire.retryDelays,
                 pingInterval: TimeInterval = LinkWire.pingInterval, silenceTimeout: TimeInterval = LinkWire.silenceTimeout,
                 handshakeTimeout: TimeInterval = LinkWire.handshakeTimeout, commandTimeout: TimeInterval = LinkWire.commandTimeout,
                 clipAckTimeout: TimeInterval = LinkClipImage.ackTimeout, clipRetryWindow: TimeInterval = LinkClipImage.retryWindow, reportsAppName: Bool = true,
                 pairingNetwork: LinkTailscale.Env? = .system,
                 log: @escaping (String) -> Void = { Log.link.info("\($0, privacy: .public)") }) {
        self.reportsAppName = reportsAppName
        self.pairingNetwork = pairingNetwork
        self.signer = signer; self.storage = storage; self.appVersion = appVersion; self.macName = macName; self.port = port
        self.retryDelays = retryDelays.isEmpty ? LinkWire.retryDelays : retryDelays
        self.pingInterval = pingInterval; self.silenceTimeout = silenceTimeout; self.handshakeTimeout = handshakeTimeout
        self.commandTimeout = commandTimeout; self.clipAckTimeout = clipAckTimeout; self.clipRetryWindow = clipRetryWindow; self.log = log
        let stored = storage.load()
        pair = stored
        state = stored == nil ? .notPaired : .connecting(attempt: 0)
        qState = state
        _ = files  // создать сразу: дальше к нему обращаются и с главной очереди, и с `queue`
    }

    // MARK: - Управление

    /// Начать держать связь с сохранённым ПК (если пара есть).
    package func start() {
        queue.async { [self] in
            running = true
            if storage.load() != nil, connection == nil, pendingPair == nil { connect() } else if storage.load() == nil { setState(.notPaired) }
        }
    }

    package func stop() {
        queue.sync { running = false; endClip(.notConnected); files.abort("stopped"); incoming.abort(); teardown(); retryTimer?.cancel(); retryTimer = nil }
    }

    /// Повторить сейчас (пробуждение Mac, смена сети, кнопка «Повторить»).
    package func retryNow() {
        queue.async { [self] in
            guard running, pendingPair == nil, storage.load() != nil else { return }
            if case .online = qState { return }
            retryTimer?.cancel(); retryTimer = nil
            teardown()
            connect()
        }
    }

    /// Отвязать ПК: если связь есть, ПК тоже забывает этот Mac (`unpair`); пара стирается, связь рвётся.
    package func forget() {
        queue.async { [self] in
            if isReady, let c = connection {
                // `unpair`, а закрывает ПК сам (§5). Свой close — только запасной, через 1 с: close сразу следом мог
                // обогнать `unpair` на стороне ПК (кадры за ним выбрасываются), и ПК не забывал Mac.
                connection = nil
                c.onText = nil; c.onBinary = nil; c.onClose = nil
                c.send(LinkCodec.encode(.unpair))
                queue.asyncAfter(deadline: .now() + 1) { c.close(code: LinkWire.Close.normal) }
            }
            // Снимок и файлы не ждут переподключения: пары больше нет, и другому ПК они уйти не должны.
            endClip(.notConnected)
            files.abort("not-paired"); incoming.abort()
            teardown(); retryTimer?.cancel(); retryTimer = nil
            try? storage.clear()
            publish { $0.pair = nil; $0.status = nil }
            setState(.notPaired)
            log("пара забыта")
        }
    }

    /// Своё имя ПК на этом Mac («Переименовать»); пустое — вернуть имя от ПК.
    package func rename(_ name: String) {
        queue.async { [self] in
            guard var stored = storage.load() else { return }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            stored.customName = trimmed.isEmpty ? nil : String(trimmed.prefix(60))
            try? storage.save(stored)
            publish { $0.pair = stored }
        }
    }

    /// Заблокировать Windows на ПК (`lock`). Ответ — за 3 с, иначе `.noAnswer`.
    package func lock(completion: @escaping @Sendable (CommandResult) -> Void) {
        command(.lock, cap: LinkWire.Cap.lock, completion: completion)
    }

    package func lock() async -> CommandResult {
        await withCheckedContinuation { c in lock { c.resume(returning: $0) } }
    }

    // MARK: живлення ПК (§6.8)

    /// Что сделать с питанием ПК. Шлётся только ПК с `"power-ctl"`, иначе сразу `.unsupported`.
    package enum PowerCommand: Equatable, Sendable {
        case restart(force: Bool)
        case shutdown(force: Bool)
        case sleep

        var message: LinkMessage {
            switch self {
            case .restart(let force): return .restart(force: force)
            case .shutdown(let force): return .shutdown(force: force)
            case .sleep: return .sleep
            }
        }
    }

    /// ПК на связи и умеет перезагрузку, выключение и сон по команде Mac.
    package var canControlPower: Bool {
        if case .online = state { return capabilities.contains(LinkWire.Cap.powerCtl) }
        return false
    }

    /// Перезагрузить, выключить или усыпить ПК. `ack` ПК — после запуска `shutdown.exe`, ждём вдвое дольше обычной команды.
    package func power(_ command: PowerCommand, completion: @escaping @Sendable (CommandResult) -> Void) {
        self.command(command.message, cap: LinkWire.Cap.powerCtl, timeout: commandTimeout * 2, completion: completion)
    }

    package func power(_ command: PowerCommand) async -> CommandResult {
        await withCheckedContinuation { c in power(command) { c.resume(returning: $0) } }
    }

    // MARK: общий буфер (§6.4)

    /// Mac решает, когда синхронизировать (по умолчанию — пока открыт стрим): ПК шлёт свой буфер только при `on`.
    /// Запоминается и повторяется после каждого `ready`.
    package func setClipSync(on: Bool, secrets: Bool) {
        queue.async { [self] in
            let changed = clipSyncWanted.on != on || clipSyncWanted.secrets != secrets
            clipSyncWanted = (on, secrets)
            if changed { sendClipSync() }
        }
    }

    private func sendClipSync() {
        guard isReady, let c = connection, pcCaps.contains(LinkWire.Cap.clipText) else { return }
        log("общий буфер: \(clipSyncWanted.on ? "вкл" : "выкл")")
        c.send(LinkCodec.encode(.clipSync(on: clipSyncWanted.on, secrets: clipSyncWanted.secrets)))
    }

    /// Текст буфера Mac → ПК. Ответ ПК — за 3 с.
    package func sendClipText(_ text: String, completion: @escaping @Sendable (CommandResult) -> Void) {
        guard text.utf8.count <= LinkClipImage.maxTextBytes else { return DispatchQueue.main.async { completion(.failed("too-large")) } }
        command(.clipText(text: text), cap: LinkWire.Cap.clipText, completion: completion)
    }

    package func sendClipText(_ text: String) async -> CommandResult {
        await withCheckedContinuation { c in sendClipText(text) { c.resume(returning: $0) } }
    }

    /// Открыть ссылку на ПК (§6.5). Ссылку проверяет вызывающий (только http/https); ПК проверяет ещё раз.
    package func openURL(_ url: String, completion: @escaping @Sendable (CommandResult) -> Void) {
        command(.openURL(url: url), cap: LinkWire.Cap.openURL, completion: completion)
    }

    package func openURL(_ url: String) async -> CommandResult {
        await withCheckedContinuation { c in openURL(url) { c.resume(returning: $0) } }
    }

    /// ПК на связи и умеет открывать ссылки.
    package var canOpenURL: Bool {
        if case .online = state { return capabilities.contains(LinkWire.Cap.openURL) }
        return false
    }

    /// ПК на связи и умеет общий буфер.
    package var canSyncClipboard: Bool {
        if case .online = state { return capabilities.contains(LinkWire.Cap.clipText) }
        return false
    }

    /// Буфер сейчас переносит RDP с этого Mac (§6.6 `clipboardViaRdp`): общий буфер MU Link на паузе в обе стороны.
    /// Только на связи: после обрыва `status` устаревший.
    package var clipboardViaRDP: Bool {
        if case .online = state { return status?.session?.clipboardViaRdp == true }
        return false
    }

    private func reply(_ id: String, _ error: String?) {
        queue.async { [weak self] in
            guard let self, self.isReady, let c = self.connection else { return }
            c.send(LinkCodec.encode(.ack(ok: error == nil, error: error), id: id))
        }
    }

    /// Кусок картинки буфера с ПК: по порядку, без пропусков; собрали — sha256 и подпись PNG, затем в буфер Mac.
    private func receivedBinary(_ data: Data, _ gen: Int) {
        guard gen == generation, isReady else { return }
        lastSeen = Date()
        if let chunk = LinkChunk(data), chunk.kind == .file { return incoming.chunk(chunk) }
        guard var job = incomingClip, let chunk = LinkChunk(data), chunk.kind == .clipImage, chunk.transfer == job.transfer else { return }
        guard chunk.offset == UInt64(job.data.count), job.data.count + chunk.data.count <= job.size else {
            incomingClip = nil
            return reply(job.id, "bad-image")
        }
        job.data.append(chunk.data)
        guard job.data.count == job.size else { incomingClip = job; return }
        incomingClip = nil
        guard LinkClipImage.sha256Hex(job.data) == job.sha256, LinkClipImage.isPNG(job.data), let handler = onClipImage else {
            return reply(job.id, onClipImage == nil ? "off" : "bad-image")
        }
        let id = job.id
        handler(job.data) { [weak self] error in self?.reply(id, error) }
    }

    private func command(_ message: LinkMessage, cap: String, timeout: TimeInterval? = nil,
                         completion: @escaping @Sendable (CommandResult) -> Void) {
        queue.async { [self] in
            guard isReady, let c = connection else { DispatchQueue.main.async { completion(.notConnected) }; return }
            guard pcCaps.contains(cap) else { DispatchQueue.main.async { completion(.unsupported) }; return }
            let id = LinkCodec.newID()
            let timer = DispatchWorkItem { [weak self] in self?.finishCommand(id, .noAnswer) }
            commands[id] = (timer, { r in DispatchQueue.main.async { completion(r) } })
            queue.asyncAfter(deadline: .now() + (timeout ?? commandTimeout), execute: timer)
            log("команда \(message.type) отправлена")
            c.send(LinkCodec.encode(message, id: id))
        }
    }

    /// Картинка в буфер ПК (§6.2): PNG кусками по 256 КиБ, ответ `ack` до 10 с после последнего куска.
    /// Обрыв посреди передачи — один повтор после переподключения, если снимку меньше 30 с.
    /// В пути всегда одна картинка: новая вытесняет прежнюю (и ждущую, и уже отправленную) — прежней `.superseded`;
    /// пришедшая позже, но снятая раньше той, что уже в пути, сразу получает `.superseded`.
    package func sendClipImage(png: Data, width: Int, height: Int, takenAt: Date = Date(),
                               completion: @escaping @Sendable (CommandResult) -> Void) {
        queue.async { [self] in
            let done: (CommandResult) -> Void = { r in DispatchQueue.main.async { completion(r) } }
            if let problem = LinkClipImage.problem(png: png, width: width, height: height) { return done(.failed(problem)) }
            if let current = clip, current.takenAt > takenAt {
                log("картинка в буфер ПК: в пути снимок новее — этот не отправляю")
                return done(.superseded)
            }
            if clip != nil { log("картинка в буфер ПК: прежний снимок заменён новым"); endClip(.superseded) }
            clipSerial += 1
            startClip(ClipJob(serial: clipSerial, png: png, width: width, height: height, takenAt: takenAt, retried: false, done: done))
        }
    }

    package func sendClipImage(png: Data, width: Int, height: Int, takenAt: Date = Date()) async -> CommandResult {
        await withCheckedContinuation { c in sendClipImage(png: png, width: width, height: height, takenAt: takenAt) { c.resume(returning: $0) } }
    }

    private func startClip(_ job: ClipJob) {
        clip = job
        guard isReady, let c = connection else { return clipFinished(job.serial, .notConnected) }
        guard pcCaps.contains(LinkWire.Cap.clipImage) else { return endClip(.unsupported) }
        let id = LinkCodec.newID(), transfer = UUID()
        let timer = DispatchWorkItem { [weak self] in self?.finishCommand(id, .noAnswer) }
        commands[id] = (timer, { [weak self] r in self?.clipFinished(job.serial, r) })
        clipCommand = id
        c.send(LinkCodec.encode(.clipImage(transfer: transfer.uuidString.lowercased(), size: job.png.count,
                                           sha256: LinkClipImage.sha256Hex(job.png), width: job.width, height: job.height), id: id))
        let count = (job.png.count + LinkChunk.maxData - 1) / LinkChunk.maxData
        log("картинка в буфер ПК: \(job.png.count) байт, \(job.width)×\(job.height), кусков \(count)")
        sendChunk(from: 0, of: job.png, transfer: transfer, id: id, on: c)
    }

    /// Кусок за куском: следующий — когда предыдущий отдан в сокет. В памяти один закодированный кусок,
    /// а `ping` и `lock` встают между кусками, а не за всей картинкой.
    private func sendChunk(from offset: Int, of png: Data, transfer: UUID, id: String, on c: LinkConnection) {
        let end = min(offset + LinkChunk.maxData, png.count)
        let chunk = LinkChunk(kind: .clipImage, transfer: transfer, offset: UInt64(offset),
                              data: png.subdata(in: png.startIndex + offset ..< png.startIndex + end))
        let queue = self.queue, boxed = UncheckedSendable(c)
        c.sendBinary(chunk.encoded) { [weak self] in
            queue.async {
                // Вытеснена, связь оборвалась или ПК уже ответил — дальше не слать.
                guard let self, self.clipCommand == id, let entry = self.commands[id], self.connection === boxed.value else { return }
                if end < png.count {
                    self.sendChunk(from: end, of: png, transfer: transfer, id: id, on: boxed.value)
                } else {
                    // Ожидание ответа — с момента, когда последний кусок ушёл в сокет.
                    queue.asyncAfter(deadline: .now() + self.clipAckTimeout, execute: entry.timer)
                }
            }
        }
    }

    /// Итог картинки на соединении: обрыв — ждать переподключения (один раз, пока снимку < 30 с), иначе — ответ вызвавшему.
    private func clipFinished(_ serial: Int, _ result: CommandResult) {
        guard var job = clip, job.serial == serial else { return }
        clipCommand = nil
        let age = Date().timeIntervalSince(job.takenAt)
        guard result == .notConnected, !job.retried, age < clipRetryWindow, storage.load() != nil else { return endClip(result) }
        job.retried = true
        clip = job
        clipExpiry?.cancel()
        let expiry = DispatchWorkItem { [weak self] in
            guard let self, self.clip?.serial == serial, self.clipCommand == nil else { return }
            self.log("картинка в буфер ПК: связь не вернулась за \(Int(self.clipRetryWindow)) с — только в буфере Mac")
            self.endClip(.notConnected)
        }
        clipExpiry = expiry
        queue.asyncAfter(deadline: .now() + max(0, clipRetryWindow - age), execute: expiry)
        log("картинка в буфер ПК: связь оборвалась, повторю после переподключения")
    }

    /// Снять картинку с пути (если есть) и ответить вызвавшему. Ожидание `ack` и повтора отменяются.
    private func endClip(_ result: CommandResult) {
        guard let job = clip else { return }
        clip = nil
        clipExpiry?.cancel(); clipExpiry = nil
        if let id = clipCommand { clipCommand = nil; commands.removeValue(forKey: id)?.timer.cancel() }
        job.done(result)
    }

    private func finishCommand(_ id: String, _ result: CommandResult) {
        guard let entry = commands.removeValue(forKey: id) else { return }
        entry.timer.cancel()
        log("команда: \(result.text)")
        entry.done(result)
    }

    /// `address` — адрес, который человек видел в окне: к нему и подключаемся, имя заново не разрешаем.
    /// Сопряжение: адрес ПК и код с экрана ПК. Текущая связь (если была) рвётся; при неудаче старая пара остаётся.
    package func pair(host: String, code: String, address: String? = nil, completion: @escaping @Sendable (PairOutcome) -> Void) {
        queue.async { [self] in
            let digits = code.filter(\.isNumber)
            guard digits.count == 6, LinkWire.url(host: host, port: port) != nil else {
                DispatchQueue.main.async { completion(.failed(.protocolError(digits.count == 6 ? L("неверный адрес") : L("код — 6 цифр")))) }
                return
            }
            // Только узел Tailscale: подключаться к проверенному адресу, а не разрешать имя заново (аудит F1).
            var target = host.trimmingCharacters(in: .whitespacesAndNewlines)
            if let env = pairingNetwork {
                let check = LinkTailscale.check(host: address ?? host, env: env)
                guard case .ok(let address, _) = check, let url = LinkWire.url(host: address, port: port), url.host != nil else {
                    log("сопряжение не начато: \(check)")
                    let why = check.refusal ?? L("неверный адрес")
                    DispatchQueue.main.async { completion(.refused(why)) }
                    return
                }
                target = address
            }
            // Снимок и файлы прежнему ПК новому не уходят.
            endClip(.notConnected)
            files.abort("not-paired"); incoming.abort()
            // Связать с другим (или тем же) ПК: прежний ПК сначала отвязывается, старая пара стирается.
            if storage.load() != nil {
                if isReady, let c = connection {
                    // Как в `forget()`: close сразу следом мог обогнать `unpair` на ПК, и прежний ПК не забывал Mac.
                    connection = nil
                    c.onText = nil; c.onBinary = nil; c.onClose = nil
                    c.send(LinkCodec.encode(.unpair))
                    queue.asyncAfter(deadline: .now() + 1) { c.close(code: LinkWire.Close.normal) }
                    log("связываю заново: прежний ПК отвязан")
                }
                try? storage.clear()
                publish { $0.pair = nil; $0.status = nil }
            }
            teardown(); retryTimer?.cancel(); retryTimer = nil
            running = true
            pendingPair = (host.trimmingCharacters(in: .whitespacesAndNewlines), digits, { outcome in DispatchQueue.main.async { completion(outcome) } })
            setState(.pairing)
            open(host: target)
        }
    }

    /// Проверка адреса для окна сопряжения (имя узла до ввода кода). Блокирует (DNS) — звать не с главного потока.
    package func pairingCheck(host: String) -> LinkTailscale.Check {
        guard let env = pairingNetwork else { return .ok(address: host, node: nil) }
        return LinkTailscale.check(host: host, env: env)
    }

    package func pair(host: String, code: String, address: String? = nil) async -> PairOutcome {
        await withCheckedContinuation { c in pair(host: host, code: code, address: address) { c.resume(returning: $0) } }
    }

    // MARK: - Подключение

    private func connect() {
        guard let stored = storage.load() else { setState(.notPaired); return }
        attempt += 1
        setState(.connecting(attempt: attempt))
        open(host: stored.host)
    }

    private func open(host: String) {
        guard let url = LinkWire.url(host: host, port: port) else { fail(.protocolError(L("неверный адрес")), detail: nil); return }
        generation += 1
        let gen = generation
        let c = LinkConnection(url: url, queue: queue)
        connection = c
        lastError = nil
        c.onReady = { [weak self] in self?.opened(gen) }
        c.onText = { [weak self] text in self?.received(text, gen) }
        c.onBinary = { [weak self] data in self?.receivedBinary(data, gen) }
        c.onClose = { [weak self] code, error in self?.closed(gen, code: code, error: error) }
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.generation == gen, !self.isReady else { return }
            self.log("рукопожатие не закончилось за \(Int(self.handshakeTimeout)) с")
            self.fail(.unreachable("handshake-timeout"), detail: nil)
        }
        handshakeTimer = timer
        queue.asyncAfter(deadline: .now() + handshakeTimeout, execute: timer)
        c.start()
    }

    private var isReady: Bool { if case .ready = phase { return true }; return false }

    /// Код ошибки от ПК для журнала и окна: только `[a-z0-9-]`, не длиннее 40; иное — «?» (аудит F15).
    package static func safeCode(_ code: String) -> String {
        guard !code.isEmpty, code.count <= 40,
              code.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }) else { return "?" }
        return code
    }

    /// Текст проверенного ПК для журнала: без управляющих символов и переводов строк, не длиннее 200.
    package static func safeText(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : $0 }).prefix(200))
    }

    // MARK: - Для отправки файлов (только на `queue`)

    /// Канал готов и ПК умеет `files`.
    var filesReady: Bool { isReady && connection != nil }
    var filesSupported: Bool { pcCaps.contains(LinkWire.Cap.files) }
    var dropSupported: Bool { pcCaps.contains(LinkWire.Cap.filesDrop) }

    /// «Беречь стрим» (§7.4): сколько подождать перед `bytes` файла (кусок Mac → ПК или `file-ack` ПК → Mac).
    func paceDelay(bytes: Int) -> TimeInterval { pacer.delay(bytes: bytes, now: ProcessInfo.processInfo.systemUptime) }

    /// Отправить запрос «куда ляжет файл» (§7.2) для перетаскивания `drag`; ответ — на `queue`, nil — нет ответа за 1 с или связи.
    func requestTarget(batch: String?, drag: String, timeout: TimeInterval = 1, completion: @escaping (LinkDropTarget?) -> Void) {
        guard isReady, let c = connection, dropSupported else { return completion(nil) }
        let id = LinkCodec.newID()
        targetProbes[id] = completion
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.targetProbes.removeValue(forKey: id)?(nil) }
        c.send(LinkCodec.encode(.fileTarget(batch: batch, drag: drag, target: nil), id: id))
    }
    /// Номер подключения: сменился — куски прежнего подключения больше не слать.
    var linkGeneration: Int { generation }

    func sendFileMessage(_ message: LinkMessage) {
        guard isReady, let c = connection else { return }
        c.send(LinkCodec.encode(message))
    }

    /// Кусок в сокет; `sent` — на `queue`, когда кусок отдан (следующий — после него).
    func sendFileChunk(_ data: Data, generation gen: Int, sent: @escaping () -> Void) {
        guard isReady, gen == generation, let c = connection else { return }
        let queue = self.queue
        let box = UncheckedSendable(sent)
        c.sendBinary(data) { queue.async { box.value() } }
    }

    func fileLog(_ text: String) { log(text) }

    // MARK: - «Беречь стрим» и папка под курсором (для приложения)

    /// Идёт стрим и «Беречь стрим» включено: файлы притормаживают, когда стриму плохо (§7.4).
    package func setStreamGuard(_ on: Bool) { queue.async { self.pacer.setGuarding(on) } }

    /// Потери из `stats` MU Stream, %.
    package func noteStreamLoss(_ percent: Double) {
        queue.async { self.pacer.observe(rttMs: nil, lossPercent: percent, now: ProcessInfo.processInfo.systemUptime) }
    }

    /// Предел скорости файлов сейчас (байт/с), nil — нет (тесты, интерфейс).
    package var fileRateLimit: Double? { queue.sync { pacer.rate } }

    /// Проба для подсказки «Отпустите: … в «Отчёты»» (§7.2): куда лягут файлы, если бросить сейчас. Ответ — на главной очереди,
    /// nil — ПК не умеет `files-drop`, нет связи или нет ответа за 1 с.
    package func probeDropTarget(drag: String, completion: @escaping @Sendable (LinkDropTarget?) -> Void) {
        queue.async { self.requestTarget(batch: nil, drag: drag) { t in DispatchQueue.main.async { completion(t) } } }
    }

    private func opened(_ gen: Int) {
        guard gen == generation, let c = connection else { return }
        let nonce = LinkCrypto.newNonce()
        phase = .waitHello(nonce: nonce)
        lastSeen = Date()
        // Имени Mac в hello нет: его получит только ПК, чья подпись проверена (auth/pair).
        // `files-in` (§7.3): Mac принимает файлы с ПК (выключено в настройках — ответит `disabled`).
        c.send(LinkCodec.encode(.hello(LinkHello(role: "mac", app: "Mac Utils", version: appVersion, caps: [LinkWire.Cap.filesIn],
                                                 pub: signer.publicKey, nonce: nonce))))
    }

    private func received(_ text: String, _ gen: Int) {
        guard gen == generation, let c = connection else { return }
        lastSeen = Date()
        let frame: LinkFrame
        do { frame = try LinkCodec.decode(text) } catch {
            log("кадр не разобран: \(error)")
            c.close(code: LinkWire.Close.protocolError)
            fail(.protocolError(L("кадр не разобран")), detail: nil)
            return
        }
        switch (phase, frame.message) {
        case let (.waitHello(nonce), .hello(pc)):
            guard pc.v >= 1, pc.role == "pc" else { return protocolFailure(c, L("версия или роль ПК")) }
            let serverMessage = LinkCrypto.message(.server, macPub: signer.publicKey, pcPub: pc.pub, clientNonce: nonce, serverNonce: pc.nonce)
            guard let sig = pc.sig, LinkCrypto.verify(pub: pc.pub, sig: sig, message: serverMessage) else {
                return protocolFailure(c, L("подпись ПК не сходится"), close: LinkWire.Close.auth)
            }
            let clientSig = signer.sign(link: LinkCrypto.message(.client, macPub: signer.publicKey, pcPub: pc.pub, clientNonce: nonce, serverNonce: pc.nonce))
            if let pending = pendingPair {
                let proof = LinkCrypto.proof(code: pending.code, message: LinkCrypto.message(.pairMac, macPub: signer.publicKey, pcPub: pc.pub,
                                                                                             clientNonce: nonce, serverNonce: pc.nonce))
                phase = .waitPaired(pc: pc, nonce: nonce)
                c.send(LinkCodec.encode(.pair(proof: proof, sig: clientSig, name: macName)))
            } else {
                guard let stored = storage.load() else { return }
                guard pc.pub == stored.pcKey else {
                    c.close(code: LinkWire.Close.auth)
                    log("\(Reason.otherPC.text): ключ \(LinkCrypto.fingerprint(pc.pub) ?? "?")")
                    return fail(.otherPC, detail: nil)
                }
                // Забыл ли ПК этот Mac, он скажет только на auth (unknown-key) — до проверки Mac он этого не раскрывает.
                phase = .waitReady(pc: pc)
                c.send(LinkCodec.encode(.auth(sig: clientSig, name: macName)))
            }

        case let (.waitPaired(pc, nonce), .paired(proof)):
            guard let pending = pendingPair,
                  LinkCrypto.proofMatches(proof, code: pending.code, message: LinkCrypto.message(.pairPC, macPub: signer.publicKey, pcPub: pc.pub,
                                                                                               clientNonce: nonce, serverNonce: pc.nonce)) else {
                return protocolFailure(c, L("ПК не подтвердил код"), close: LinkWire.Close.pairing)
            }
            // Тот же ПК связан заново — своё имя на Mac сохраняется.
            let previous = storage.load()
            // Имя ПК придёт в ready; пока — пустое.
            let newPair = LinkPair(host: pending.host, pcKey: pc.pub, pcName: "",
                                   customName: previous?.pcKey == pc.pub ? previous?.customName : nil)
            do { try storage.save(newPair) } catch {
                log("пару не сохранить: \(error)")
                return protocolFailure(c, L("пару не сохранить"))
            }
            publish { $0.pair = newPair }
            log("связано, ключ ПК \(LinkCrypto.fingerprint(pc.pub) ?? "?")")
            phase = .waitReady(pc: pc)

        case let (.waitReady(pc), .ready(pcName)):
            phase = .ready
            // Подпись ПК проверена — его имя приложения («MU Station», у старых — «Mac Utils Share») идёт в тексты Mac.
            if reportsAppName { PCAppName.update(pc.app) }
            pcCaps = pc.caps
            publish { $0.capabilities = pc.caps }
            handshakeTimer?.cancel(); handshakeTimer = nil
            attempt = 0
            if var stored = storage.load(), stored.pcName != pcName, !pcName.isEmpty {
                stored.pcName = pcName
                try? storage.save(stored)
                publish { $0.pair = stored }
            }
            if let pending = pendingPair {
                pendingPair = nil
                pending.done(.paired(pcName: pcName.isEmpty ? L("ПК") : pcName))
            }
            setState(.online(pingMs: nil))
            log("на связи с «\(pcName)»")
            startPing()
            // Общий буфер: ПК узнаёт, включён ли он, после каждого подключения — и «вкл», и «выкл» (ревью #236):
            // Mac Utils могли перезапустить при открытом стриме, а ПК должен выключиться, а не ждать.
            sendClipSync()
            // Картинка, оборвавшаяся при прошлом подключении, — повтор (один раз).
            if let waiting = clip, clipCommand == nil { clipExpiry?.cancel(); clipExpiry = nil; startClip(waiting) }
            // Файлы: докачка с места обрыва.
            files.linkUp()

        case (.ready, .fileAccept), (.ready, .fileAck), (.ready, .fileDone):
            files.received(frame.message)

        case let (.ready, .fileCancel(file, reason, sha256, size)):
            // Файл входящий (§7.3) — приёмнику; иначе — отправке (§7.2). С ключом — убрать недокачанное у себя.
            let owned = incoming.owns(file)
            if owned || sha256 != nil { incoming.cancelled(file: file, reason: reason, sha256: sha256, size: size) }
            if !owned { files.received(frame.message) }

        case let (.ready, .fileOffer(file, name, size, sha256, _, batch, batchSize)):
            incoming.offer(file: file, name: name, size: size, sha256: sha256, batch: batch, batchSize: batchSize)

        case let (.ready, .fileTarget(_, _, target)):
            targetProbes.removeValue(forKey: frame.id)?(target ?? .fallback)

        case (.ready, .ping(let t)):
            c.send(LinkCodec.encode(.pong(t: t), id: frame.id))

        case (.ready, .pong):
            guard let sent = pings.removeValue(forKey: frame.id) else { return }
            let ms = max(0, Int((Date().timeIntervalSince(sent) * 1000).rounded()))
            pacer.observe(rttMs: ms, now: ProcessInfo.processInfo.systemUptime)
            setState(.online(pingMs: ms))

        case (.ready, .status(let s)):
            // Только после ready: до проверки подписи чужой узел не может показать в настройках своё имя и аптайм.
            // Имя — до publish: подписчики status сразу строят тексты с ним.
            if reportsAppName { PCAppName.update(s.app) }
            publish { $0.status = s }

        case (.ready, .clipText(let text)):
            // Текст буфера с ПК (§6.4). Нет обработчика (общий буфер выключен) — `off`.
            guard let handler = onClipText else { return c.send(LinkCodec.encode(.ack(ok: false, error: "off"), id: frame.id)) }
            guard text.utf8.count <= LinkClipImage.maxTextBytes else { return c.send(LinkCodec.encode(.ack(ok: false, error: "too-large"), id: frame.id)) }
            let id = frame.id
            handler(text) { [weak self] error in self?.reply(id, error) }

        case let (.ready, .clipImage(transfer, size, sha256, width, height)):
            // Картинка буфера с ПК (§6.4: те же кадры, что Mac → ПК по §6.2); следом куски вида 2.
            guard onClipImage != nil else { return c.send(LinkCodec.encode(.ack(ok: false, error: "off"), id: frame.id)) }
            guard size > 0, size <= LinkClipImage.maxBytes, width <= LinkClipImage.maxSide, height <= LinkClipImage.maxSide,
                  let uuid = UUID(uuidString: transfer) else {
                incomingClip = nil
                return c.send(LinkCodec.encode(.ack(ok: false, error: "too-large"), id: frame.id))
            }
            incomingClip = (frame.id, uuid, size, sha256.lowercased(), Data())

        case (.ready, .ack(let ok, let error)):
            finishCommand(frame.id, ok ? .done : (error == "unsupported" ? .unsupported : .failed(error ?? L("без причины"))))

        case (.ready, .unpair):
            // ПК отвязал этот Mac: пары больше нет, повторов нет.
            log("ПК отвязал этот Mac")
            endClip(.notConnected)
            files.abort("not-paired"); incoming.abort()
            try? storage.clear()
            publish { $0.pair = nil; $0.status = nil }
            teardown(); retryTimer?.cancel(); retryTimer = nil
            setState(.notPaired)

        case (_, .error(let code, let message, _)):
            lastError = frame.message
            // Текст ПК — в журнал только после проверки его подписи (ready); до неё — лишь код (аудит F15).
            log(isReady ? "ПК: ошибка \(Self.safeCode(code)) — \(Self.safeText(message))" : "ПК: ошибка \(Self.safeCode(code))")

        default:
            // Незнакомые сообщения (новая версия ПК) и не к месту пришедшие — молча мимо.
            break
        }
    }

    private func protocolFailure(_ c: LinkConnection, _ message: String, close: UInt16 = LinkWire.Close.protocolError) {
        c.close(code: close)
        fail(.protocolError(message), detail: nil)
    }

    private func closed(_ gen: Int, code: UInt16?, error: String?) {
        guard gen == generation else { return }
        let wasReady = isReady
        if wasReady { files.linkDown(); incoming.linkDown() }
        connection = nil
        stopTimers()
        phase = .idle
        if let pending = pendingPair {
            pendingPair = nil
            let outcome: PairOutcome
            switch lastError {
            case let .error("bad-code", _, left)?: outcome = .badCode(attemptsLeft: left)
            case .error("code-burned", _, _)?: outcome = .codeBurned
            case .error("pairing-closed", _, _)?: outcome = .closed
            case .error("update-required", _, _)?: outcome = .updateMac
            // Сопряжение — до проверки ключа Mac: текст узла в окно не попадает, только его код (аудит F15).
            case let .error(code, _, _)?: outcome = .failed(.protocolError(Self.safeCode(code)))
            default: outcome = .failed(.unreachable(error))
            }
            log("сопряжение не вышло: \(outcome.text)")
            pending.done(outcome)
            afterPairing()
            return
        }
        if case let .error(errCode, _, _)? = lastError, errCode == "unknown-key" {
            return fail(.forgotten, detail: nil)
        }
        if case .error("update-required", _, _)? = lastError {
            log("ПК просит обновить Mac Utils")
            return fail(.updateMac, detail: nil)
        }
        let reason: Reason = code == LinkWire.Close.replaced ? .protocolError(L("подключился другой экземпляр")) : .unreachable(error)
        log(wasReady ? "связь потеряна (код \(code.map(String.init) ?? "—"), \(error ?? "без ошибки сети"))" : "не подключиться: \(error ?? "закрыто")")
        fail(reason, detail: nil)
    }

    /// После неудачного сопряжения: вернуться к старой паре (если была).
    private func afterPairing() {
        if storage.load() != nil, running { scheduleRetry(.unreachable(nil), immediate: true) } else { setState(storage.load() == nil ? .notPaired : .offline(.unreachable(nil), retryIn: nil)) }
    }

    private func fail(_ reason: Reason, detail: String?) {
        if let detail { log("\(reason.text): \(detail)") }
        teardown()
        if let pending = pendingPair {
            pendingPair = nil
            pending.done(.failed(reason))
            afterPairing()
            return
        }
        scheduleRetry(reason, immediate: false)
    }

    private func scheduleRetry(_ reason: Reason, immediate: Bool) {
        guard running, reason.retries, storage.load() != nil else {
            setState(storage.load() == nil ? .notPaired : .offline(reason, retryIn: nil))
            return
        }
        let delay = immediate ? 0 : retryDelays[min(max(attempt - 1, 0), retryDelays.count - 1)]
        setState(.offline(reason, retryIn: delay))
        retryTimer?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.running, self.connection == nil, self.pendingPair == nil else { return }
            self.retryTimer = nil
            self.connect()
        }
        retryTimer = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func startPing() {
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + pingInterval, repeating: pingInterval)
        let gen = generation
        timer.setEventHandler { [weak self] in
            guard let self, gen == self.generation, let c = self.connection else { return }
            if Date().timeIntervalSince(self.lastSeen) > self.silenceTimeout {
                self.log("тишина дольше \(Int(self.silenceTimeout)) с — переподключаюсь")
                c.close(code: LinkWire.Close.timeout)
                self.fail(.unreachable("heartbeat-timeout"), detail: nil)
                return
            }
            let id = LinkCodec.newID()
            self.pings = self.pings.filter { Date().timeIntervalSince($0.value) < self.silenceTimeout }
            self.pings[id] = Date()
            c.send(LinkCodec.encode(.ping(t: Int64(Date().timeIntervalSince1970 * 1000)), id: id))
        }
        pingTimer = timer
        timer.resume()
    }

    private func stopTimers() {
        pingTimer?.cancel(); pingTimer = nil
        handshakeTimer?.cancel(); handshakeTimer = nil
        pings = [:]
        // Связь оборвалась — ждать подтверждения команд больше нечего.
        for id in Array(commands.keys) { finishCommand(id, .notConnected) }
        let probes = targetProbes.values
        targetProbes = [:]
        for done in probes { done(nil) }
    }

    private func teardown() {
        generation += 1
        if isReady { files.linkDown(); incoming.linkDown() }
        pcCaps = []
        publish { $0.capabilities = [] }
        stopTimers()
        phase = .idle
        if let c = connection { connection = nil; c.close(code: LinkWire.Close.normal) }
    }

    private func setState(_ s: State) {
        guard s != qState else { return }
        qState = s
        publish { $0.state = s }
    }

    private func publish(_ change: @escaping (LinkClient) -> Void) {
        DispatchQueue.main.async { [weak self] in if let self { change(self) } }
    }
}
