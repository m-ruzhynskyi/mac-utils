import AppKit
import Combine
import MUCore
import MUDropShelf
import MUL10n
import MULink
import MUPCFiles
import MUPCStatus
import SwiftUI

/// Файлы Mac → ПК (MOON-4) в приложении: передача `MUPCFiles` поверх MU Link (`LinkClient.files`), окно прогресса,
/// цель «На <ПК>» на полке и зона во вкладке «ПК». Приём на ПК — только у связанного Mac (§6.1).
@MainActor
enum PCFilesCenter {
    static let transport = LinkFilesTransport()
    static let transfer = PCFileTransfer(transport: transport)
    private static let panel = PCFileProgressPanel(transfer: transfer)
    private static var cancellables: Set<AnyCancellable> = []

    /// Можно бросать файлы: функция включена, связь есть и ПК принимает файлы.
    static var available: Bool { PCFilesPrefs.isEnabled() && transport.canSend }

    static func start() {
        panel.start()
        // Имя цели — того ПК, куда файлы и уходят (`LinkCenter.client`, первый ПК MU Link), а не ПК монитора:
        // у владельца монитор следит за ptah из Moonlight, а файлы идут на «PC».
        LinkCenter.client.$pair
            .map { $0?.displayName }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { name in MainActor.assumeIsolated { syncShelf(name: name) } }
            .store(in: &cancellables)
        // Подпись цели на полке — на выбранном языке: сменили язык — пересоздать.
        NotificationCenter.default.publisher(for: .appLanguageChanged)
            .receive(on: RunLoop.main)
            .sink { _ in MainActor.assumeIsolated { syncShelf(name: LinkCenter.client.pair?.displayName) } }
            .store(in: &cancellables)
    }

    /// «На <ПК>» на полке: имя ПК пары, куда идут файлы; пары нет — «На ПК».
    static func shelfTitle(pcName: String?) -> String { L("На %@", pcName ?? L("ПК")) }

    static func stop() {
        cancellables.removeAll()
        DropShelf.shared.extraTarget = nil
    }

    /// Цель на полке — «На <имя ПК>», видна, только когда можно отправлять.
    private static func syncShelf(name: String?) {
        DropShelf.shared.extraTarget = ShelfDropTarget(title: shelfTitle(pcName: name), subtitle: PCFilePlaces.pcFolder, symbol: "pc",
                                                       isAvailable: { MainActor.assumeIsolated { available } },
                                                       drop: { urls in MainActor.assumeIsolated { transfer.start(urls) } })
    }
}

/// Транспорт `MUPCFiles` → MU Link.
@MainActor
final class LinkFilesTransport: PCFileTransport {
    var canSend: Bool { LinkCenter.client.canSendFiles }

    func send(_ items: [PCFileItem], onEvent: @escaping @MainActor (PCFileEvent) -> Void) -> Bool {
        let linkItems = items.map { LinkFileSender.Item(url: $0.url, name: $0.name, size: $0.size) }
        return LinkCenter.client.files.send(linkItems) { event in
            let mapped = Self.map(event)
            DispatchQueue.main.async { MainActor.assumeIsolated { onEvent(mapped) } }
        }
    }

    func cancel() { LinkCenter.client.files.cancel() }

    nonisolated static func map(_ event: LinkFileSender.Event) -> PCFileEvent {
        switch event {
        case .preparing(let i): return .preparing(index: i)
        case let .progress(b, t, i): return .progress(bytes: b, total: t, index: i)
        case .waiting: return .waiting
        case .finished(.done(let names, let skipped)): return .done(names: names, skipped: skipped)
        case .finished(.cancelled): return .cancelled
        case .finished(.unsupported): return .unsupported
        case .finished(.failed(let why)): return .failed(why)
        }
    }
}

/// Зона «Перетащите файлы сюда» во вкладке «ПК»: следит за связью MU Link и называет ПК, куда уйдут файлы (над ней —
/// заголовок монитора, а это может быть другой ПК).
struct PCFilesPanelBlock: View {
    @ObservedObject var client: LinkClient
    @ObservedObject var transfer: PCFileTransfer
    @AppStorage(PCFilesPrefs.enabled) private var enabled = true

    var body: some View {
        if enabled {
            PCFileDropZone(transfer: transfer, available: client.canSendFiles, pcName: client.pair?.displayName)
        }
    }
}
