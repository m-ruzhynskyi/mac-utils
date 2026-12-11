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
}

/// Куда отправлять (модуль от MU Link не зависит).
@MainActor
package protocol PCFileTransport: AnyObject {
    /// На связи и ПК принимает файлы.
    var canSend: Bool { get }
    /// false — уже идёт другой пакет.
    func send(_ items: [PCFileItem], onEvent: @escaping @MainActor (PCFileEvent) -> Void) -> Bool
    func cancel()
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

    /// Перетащили файлы. Большие — сначала спросить («Отправить» → `confirm()`).
    package func start(_ urls: [URL]) {
        // Брошенное во время передачи не пропадает молча.
        guard !isActive else { return busy(Self.busyText) }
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
        let total = batch.total
        let accepted = transport.send(items) { [weak self] event in self?.handle(event, items: items, total: total) }
        phase = accepted ? .preparing(name: items[0].name) : .failed(L("На ПК уже идёт другая передача"))
    }

    package func handle(_ event: PCFileEvent, items: [PCFileItem], total: Int) {
        switch event {
        case .preparing(let index):
            if case .sending = phase { return }
            phase = .preparing(name: items[min(index, items.count - 1)].name)
        case let .progress(bytes, total, index):
            filesDone = index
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
            return skipped.isEmpty ? L("В «%@»", PCFilePlaces.pcFolder) : L("ПК не принял имена: %@", skipped.prefix(3).joined(separator: ", "))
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

    private var totalBytes: Int {
        switch phase {
        case .sending(_, let t), .waiting(_, let t): return t
        default: return pendingTotal
        }
    }
    private var pendingTotal = 0
}
