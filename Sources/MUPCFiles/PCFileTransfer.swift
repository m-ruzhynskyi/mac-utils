import Foundation
import MUCore
import MUDesign

/// События передачи от транспорта (MU Link: `LinkFileSender`; связка — в приложении).
package enum PCFileEvent: Equatable, Sendable {
    case preparing(index: Int)
    case progress(bytes: Int, total: Int, index: Int)
    /// Связи нет — ждём ПК.
    case waiting
    case done(names: [String], skipped: [String])
    case cancelled
    case unsupported
    /// Код причины от протокола: `no-space`, `not-paired`, `bad-hash`, `io`, `read`.
    case failed(String)
    /// Куда ляжет пакет на ПК (MU Link §7.2 «папка под курсором»).
    case place(PCDropPlace)
}

/// Куда ложатся файлы на ПК: папка окна Проводника под курсором, рабочий стол или «С Mac».
package enum PCDropPlace: Equatable, Sendable {
    case folder(String)
    case desktop
    case standard

    /// «в «Отчёты»», «на рабочий стол», «в «С Mac»».
    package var phrase: String {
        switch self {
        case .folder(let name): return L("в «%@»", name)
        case .desktop: return L("на рабочий стол")
        case .standard: return L("в «%@»", PCFilePlaces.folderName)
        }
    }

    /// «Отчёты», «Рабочий стол», «С Mac» — коротко, для плашки.
    package var short: String {
        switch self {
        case .folder(let name): return "«\(name)»"
        case .desktop: return L("рабочий стол")
        case .standard: return "«\(PCFilePlaces.folderName)»"
        }
    }
}

/// Строка передачи над стримом (плашка Mac Utils над Moonlight или панель MU Stream).
package struct PCFileStreamLine: Equatable, Sendable {
    package var text: String
    package var fraction: Double?
    package var cancellable: Bool
}

/// Куда отправлять (модуль от MU Link не зависит).
@MainActor
package protocol PCFileTransport: AnyObject {
    /// На связи и ПК принимает файлы.
    var canSend: Bool { get }
    /// false — уже идёт другой пакет. `drag` — брошено в окно MU Stream в этом перетаскивании: в папку под курсором ПК
    /// (§7.2); nil — в «С Mac».
    func send(_ items: [PCFileItem], drag: String?, onEvent: @escaping @MainActor (PCFileEvent) -> Void) -> Bool
    /// Пакет `batch`, уже привязанный к папке под курсором (`bind`).
    func send(_ items: [PCFileItem], batch: String, onEvent: @escaping @MainActor (PCFileEvent) -> Void) -> Bool
    /// Привязать пакет к папке под курсором ПК сразу после броска (§7.2) — до сбора файлов и вопроса «больше 2 ГБ»:
    /// ПК даёт папку только по свежей пробе того же `drag`. `onPlace` — куда ляжет (nil — ПК не ответил).
    func bind(batch: String, drag: String, onPlace: @escaping @MainActor (PCDropPlace?) -> Void)
    func cancel()
}

package extension PCFileTransport {
    func send(_ items: [PCFileItem], batch: String, onEvent: @escaping @MainActor (PCFileEvent) -> Void) -> Bool {
        send(items, drag: nil, onEvent: onEvent)
    }
    func bind(batch: String, drag: String, onPlace: @escaping @MainActor (PCDropPlace?) -> Void) { onPlace(nil) }
}

/// Передача на ПК для окна прогресса: один пакет за раз.
@MainActor
package final class PCFileTransfer: ObservableObject {
    package enum Phase: Equatable {
        case idle
        /// Больше 2 ГБ — спросить до начала.
        case confirm(count: Int, total: Int)
        case preparing(name: String)
        case sending(bytes: Int, total: Int)
        /// Связи нет — докачаем, когда ПК вернётся.
        case waiting(bytes: Int, total: Int)
        case done(count: Int, total: Int, skipped: [String])
        case failed(String)
    }

    @Published package private(set) var phase: Phase = .idle
    @Published package private(set) var bytesPerSecond: Double?
    @Published package private(set) var count = 0
    /// Куда ложится пакет на ПК (известно у ПК с «папкой под курсором»); nil — «С Mac» по старинке.
    @Published package private(set) var place: PCDropPlace?
    /// Имя текущего файла (для строки над стримом).
    @Published package private(set) var currentName = ""
    private var items: [PCFileItem] = []
    /// Пакет, привязанный к папке под курсором (бросок в окно MU Stream); nil — в «С Mac».
    private var boundBatch: String?

    private weak var transport: PCFileTransport?
    private var pending: PCFileBatch.Result?
    private var speed = PCFileSpeed()
    private let clock: () -> TimeInterval

    package init(transport: PCFileTransport?, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.transport = transport
        self.clock = clock
    }

    package func attach(_ transport: PCFileTransport) { self.transport = transport }

    package static var busyText: String { L("Идёт передача — дождитесь или отмените") }
    /// Сказать, что занято (по умолчанию — уведомление Mac Utils).
    package var busy: (String) -> Void = { Toast.show($0, symbol: "hourglass", tint: .orange) }
    /// Сколько файлов пакета уже на ПК (номер текущего файла).
    private var filesDone = 0

    package var isActive: Bool {
        switch phase {
        case .confirm, .preparing, .sending, .waiting: return true
        default: return false
        }
    }

    /// Перетащили файлы. Большие — сначала спросить («Отправить» → `confirm()`). `drag` — брошено в окно MU Stream в этом перетаскивании.
    package func start(_ urls: [URL], drag: String? = nil) {
        // Брошенное во время передачи не пропадает молча.
        guard !isActive else { return busy(Self.busyText) }
        place = nil
        boundBatch = nil
        // Сразу, до сбора файлов и вопроса «больше 2 ГБ»: проба этого перетаскивания на ПК ещё свежая (§7.2).
        if let drag, let transport {
            let id = UUID().uuidString.lowercased()
            boundBatch = id
            transport.bind(batch: id, drag: drag) { [weak self] place in
                guard let self, self.boundBatch == id, let place else { return }
                self.place = place
            }
        }
        let batch = PCFileBatch.collect(urls)
        guard !batch.items.isEmpty else {
            phase = .failed(batch.unreadable.isEmpty ? L("Нечего отправлять: пустые папки")
                            : L("Не прочитать: %@", batch.unreadable.prefix(3).joined(separator: ", ")))
            return
        }
        if batch.needsConfirm {
            pending = batch
            phase = .confirm(count: batch.items.count, total: batch.total)
            return
        }
        begin(batch)
    }

    package func confirm() {
        guard case .confirm = phase, let batch = pending else { return }
        pending = nil
        begin(batch)
    }

    package func cancel() {
        switch phase {
        case .confirm:
            pending = nil
            phase = .idle
        case .preparing, .sending, .waiting:
            transport?.cancel()
        default:
            phase = .idle
        }
    }

    /// Убрать итог (окно закрыли).
    package func dismiss() {
        guard !isActive else { return }
        phase = .idle
    }

    private func begin(_ batch: PCFileBatch.Result) {
        guard let transport else { phase = .failed(Self.reasonText("not-connected")); return }
        speed.reset()
        bytesPerSecond = nil
        count = batch.items.count
        pendingTotal = batch.total
        filesDone = 0
        let items = batch.items
        self.items = items
        currentName = items[0].name
        let total = batch.total
        let onEvent: @MainActor (PCFileEvent) -> Void = { [weak self] event in self?.handle(event, items: items, total: total) }
        let accepted = boundBatch.map { transport.send(items, batch: $0, onEvent: onEvent) } ?? transport.send(items, drag: nil, onEvent: onEvent)
        phase = accepted ? .preparing(name: items[0].name) : .failed(L("На ПК уже идёт другая передача"))
    }

    package func handle(_ event: PCFileEvent, items: [PCFileItem], total: Int) {
        switch event {
        case .preparing(let index):
            if case .sending = phase { return }
            phase = .preparing(name: items[min(index, items.count - 1)].name)
        case let .progress(bytes, total, index):
            filesDone = index
            currentName = items.isEmpty ? currentName : items[min(index, items.count - 1)].name
            speed.add(bytes: bytes, at: clock())
            bytesPerSecond = speed.bytesPerSecond
            phase = .sending(bytes: bytes, total: total)
        case .waiting:
            let done: Int
            switch phase {
            case .sending(let b, _), .waiting(let b, _): done = b
            default: done = 0
            }
            speed.reset()
            bytesPerSecond = nil
            phase = .waiting(bytes: done, total: total)
        case let .done(names, skipped):
            phase = .done(count: names.count, total: total, skipped: skipped)
        case .cancelled:
            phase = .idle
        case .place(let p):
            place = p
        case .unsupported:
            phase = .failed(L("%@ на ПК не принимает файлы — обновите его", PCAppName.current))
        case .failed(let reason):
            // Место кончилось на середине пакета — часть уже на ПК.
            if reason == "no-space", filesDone > 0 {
                phase = .failed(L("На ПК кончилось место: отправлено %@ из %lld", PCFileText.files(filesDone), count))
            } else {
                phase = .failed(Self.reasonText(reason))
            }
        }
    }

    package static func reasonText(_ code: String) -> String {
        switch code {
        case "no-space": return L("На ПК мало места — ничего не отправлено")
        case "not-paired": return L("ПК не связан с этим Mac — свяжите их на странице «Windows-ПК»")
        case "not-connected": return L("Нет связи с ПК")
        case "bad-hash": return L("Файл не сошёлся при проверке — попробуйте ещё раз")
        case "read": return L("Не прочитать файл на Mac")
        case "disabled": return L("На ПК выключен приём файлов")
        case "stopped": return L("Передача остановлена — отправьте файлы ещё раз")
        default: return L("ПК не принял файлы (%@)", code)
        }
    }

    // MARK: - Тексты окна

    /// «На ПК: 2 файла · 18,4 МБ».
    package var title: String {
        switch phase {
        case .idle: return ""
        case let .confirm(count, total): return L("Отправить на ПК %@ · %@?", PCFileText.files(count), PCFileText.bytes(total))
        case .preparing, .sending, .waiting: return L("На ПК: %@ · %@", PCFileText.files(count), PCFileText.bytes(totalBytes))
        case let .done(n, total, _): return L("На ПК: %@ · %@ — готово", PCFileText.files(n), PCFileText.bytes(total))
        case .failed(let why): return why
        }
    }

    /// «7,1 МБ/с · ещё 2 с · пропадёт свет — докачаем, когда ПК вернётся».
    package var detail: String? {
        switch phase {
        case .confirm: return L("Больше 2 ГБ — передача займёт время. Пропадёт свет — докачаем, когда ПК вернётся")
        case .preparing(let name): return L("Проверяю «%@»…", name)
        case let .sending(bytes, total):
            let resume = L("пропадёт свет — докачаем, когда ПК вернётся")
            guard let speed = bytesPerSecond, speed > 0 else { return resume }
            return "\(PCFileText.speed(speed)) · \(PCFileText.remaining(Double(total - bytes) / speed)) · \(resume)"
        case .waiting: return L("Нет связи с ПК — докачаем с места обрыва, когда он вернётся")
        case let .done(_, _, skipped):
            guard skipped.isEmpty else { return L("ПК не принял имена: %@", skipped.prefix(3).joined(separator: ", ")) }
            return place.map { L("На ПК %@", $0.phrase) } ?? L("В «%@»", PCFilePlaces.pcFolder)
        default: return nil
        }
    }

    /// Доля 0…1 для полосы; nil — полосы нет.
    package var fraction: Double? {
        switch phase {
        case let .sending(b, t), let .waiting(b, t): return t > 0 ? Double(b) / Double(t) : 1
        case .preparing: return 0
        case .done: return 1
        default: return nil
        }
    }

    /// Строка над стримом: «Фото.zip → «Отчёты» · 2 из 3 · 38 МБ/с · ~1 мин»; nil — показывать нечего.
    package var streamLine: PCFileStreamLine? {
        let where_ = (place ?? .standard).short
        switch phase {
        case .idle, .confirm: return nil
        case .preparing(let name):
            return PCFileStreamLine(text: L("Проверяю «%@»…", name), fraction: nil, cancellable: true)
        case let .sending(bytes, total):
            var parts = ["\(currentName) → \(where_)"]
            if count > 1 { parts.append(L("%1$lld из %2$lld", min(filesDone + 1, count), count)) }
            if let speed = bytesPerSecond, speed > 0 {
                parts.append(PCFileText.speed(speed))
                parts.append(PCFileText.remaining(Double(total - bytes) / speed))
            }
            return PCFileStreamLine(text: parts.joined(separator: " · "), fraction: total > 0 ? Double(bytes) / Double(total) : 1, cancellable: true)
        case .waiting:
            return PCFileStreamLine(text: L("Жду ПК — докачаю с места обрыва"), fraction: nil, cancellable: true)
        case let .done(n, _, skipped):
            let text = skipped.isEmpty ? L("Готово: %1$@ %2$@", PCFileText.files(n), (place ?? .standard).phrase)
                : L("ПК не принял имена: %@", skipped.prefix(3).joined(separator: ", "))
            return PCFileStreamLine(text: text, fraction: 1, cancellable: false)
        case .failed(let why):
            return PCFileStreamLine(text: why, fraction: nil, cancellable: false)
        }
    }

    private var totalBytes: Int {
        switch phase {
        case .sending(_, let t), .waiting(_, let t): return t
        default: return pendingTotal
        }
    }
    private var pendingTotal = 0
}
