import Foundation
import MUCore

/// События приёма ПК → Mac (MU Link §7.3; связка с `LinkFileReceiver` — в приложении, модуль от MU Link не зависит).
package enum PCIncomingEvent: Equatable, Sendable {
    case progress(batch: String, name: String, bytes: Int, total: Int)
    case fileDone(batch: String, url: URL)
    case finished(batch: String, urls: [URL])
    case waiting(batch: String)
    case failed(batch: String, reason: String)
}

/// Тихое уведомление Mac Utils о принятом (без звука, Finder сам не открывается).
package struct PCInboxNotice: Equatable, Sendable {
    package var title: String
    package var body: String
    /// Что показать в Finder по кнопке; пусто — кнопки нет.
    package var reveal: [URL]
}

/// Приём файлов с ПК для интерфейса: что идёт сейчас и что сказать по итогу.
@MainActor
package final class PCFileInbox: ObservableObject {
    package enum Phase: Equatable {
        case idle
        case receiving(name: String, bytes: Int, total: Int)
        /// Связь пропала посреди файла — докачаем, когда ПК вернётся.
        case waiting
    }

    @Published package private(set) var phase: Phase = .idle
    /// Сказать человеку (по умолчанию — ничего; приложение показывает уведомление).
    package var notify: (PCInboxNotice) -> Void = { _ in }
    /// Имя ПК для текстов.
    package var pcName: () -> String = { L("ПК") }
    /// «Отменить» в строке приёма (приложение: `LinkFileReceiver.cancelIncoming`).
    package var onCancel: () -> Void = {}
    private let size: (URL) -> Int

    package init(size: @escaping (URL) -> Int = PCFileInbox.fileSize) { self.size = size }

    package func handle(_ event: PCIncomingEvent) {
        switch event {
        case let .progress(_, name, bytes, total):
            phase = .receiving(name: name, bytes: bytes, total: total)
        case .fileDone:
            break
        case .waiting:
            phase = .waiting
        case .finished(_, let urls):
            phase = .idle
            guard !urls.isEmpty else { return }
            notify(Self.received(urls, from: pcName(), size: size))
        case .failed(_, let reason):
            phase = .idle
            // Отменил человек (на ПК или здесь) или выключил приём — он и так знает.
            guard reason != "cancelled", reason != "disabled" else { return }
            notify(PCInboxNotice(title: L("Файлы с «%@» не получены", pcName()), body: Self.reasonText(reason), reveal: []))
        }
    }

    /// Отменить приём: текущий файл и остальные файлы пакета (§7.3).
    package func cancel() {
        guard phase != .idle else { return }
        onCancel()
    }

    /// Строка приёма с кнопкой «Отменить»: над стримом и в уведомлении. nil — ничего не идёт.
    package var line: PCFileStreamLine? {
        switch phase {
        case .idle: return nil
        case let .receiving(name, bytes, total):
            let percent = total > 0 ? min(100, bytes * 100 / total) : 100
            return PCFileStreamLine(text: L("%1$@ с «%2$@» · %3$lld %%", name, pcName(), percent),
                                    fraction: total > 0 ? Double(bytes) / Double(total) : 1, cancellable: true)
        case .waiting:
            return PCFileStreamLine(text: L("Жду «%@» — докачаю с места обрыва", pcName()), fraction: nil, cancellable: true)
        }
    }

    /// «Получено с «Рабочий ПК»» · «Смета-v3.pdf и ещё 1 файл · 2,7 МБ».
    package static func received(_ urls: [URL], from pc: String, size: (URL) -> Int) -> PCInboxNotice {
        let total = urls.reduce(0) { $0 + size($1) }
        let first = urls[0].lastPathComponent
        let what = urls.count == 1 ? first : L("%1$@ и ещё %2$@", first, PCFileText.files(urls.count - 1))
        return PCInboxNotice(title: L("Получено с «%@»", pc), body: "\(what) · \(PCFileText.bytes(total))", reveal: urls)
    }

    package static func reasonText(_ code: String) -> String {
        switch code {
        case "no-space": return L("На Mac мало места")
        case "io": return L("Не записать в папку приёма — проверьте её в настройках «ПК › Файлы»")
        case "bad-hash": return L("Файл не сошёлся при проверке — отправьте его ещё раз")
        case "not-paired": return L("ПК больше не связан с этим Mac")
        default: return L("Не вышло (%@)", code)
        }
    }

    package nonisolated static func fileSize(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }
}

extension PCFilesPrefs {
    /// «Принимать файлы с ПК» (§7.3), по умолчанию включено.
    package static let receive = "pcFiles.receive"
    /// Папка приёма (путь); нет — «Загрузки › С ПК» на языке интерфейса при первом приёме.
    package static let receiveFolder = "pcFiles.receiveFolder"
    /// «Беречь стрим» (§7.4), по умолчанию включено.
    package static let guardStream = "pcFiles.guardStream"

    package static func receives(in d: UserDefaults = .standard) -> Bool { d.object(forKey: receive) as? Bool ?? true }
    package static func guardsStream(in d: UserDefaults = .standard) -> Bool { d.object(forKey: guardStream) as? Bool ?? true }

    /// Имя папки приёма по умолчанию — на языке интерфейса.
    package static var defaultFolderName: String { L("С ПК") }

    /// Папка приёма: сохранённая или «Загрузки › С ПК». Первый раз путь запоминается — смена языка папку не меняет.
    package static func receiveFolderURL(in d: UserDefaults = .standard,
                                         downloads: URL? = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first) -> URL? {
        if let path = d.string(forKey: receiveFolder), path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: true) }
        guard let downloads else { return nil }
        let url = downloads.appendingPathComponent(defaultFolderName, isDirectory: true)
        d.set(url.path, forKey: receiveFolder)
        return url
    }

    /// «Загрузки › С ПК» — путь для строки настроек: внутри «Загрузок» — через «›», иначе — имя папки.
    package static func folderTitle(_ url: URL, downloads: URL? = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first) -> String {
        if let downloads, url.deletingLastPathComponent().standardizedFileURL == downloads.standardizedFileURL {
            return L("Загрузки › %@", url.lastPathComponent)
        }
        return url.lastPathComponent
    }
}
