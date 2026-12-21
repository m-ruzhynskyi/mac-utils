import AppKit
import Combine
import MUCore
import MUDropShelf
import MUL10n
import MUDesign
import MULink
import MUPCDesktop
import MUPCFiles
import MUPCStatus
import SwiftUI

/// Файлы Mac ↔ ПК в приложении поверх MU Link. Mac → ПК (MOON-4, §7.2): передача `MUPCFiles`, окно прогресса, цель
/// «На <ПК>» на полке, зона во вкладке «ПК» и бросок в окно MU Stream (папка под курсором ПК). ПК → Mac (§7.3): приём в
/// «Загрузки › С ПК» с тихим уведомлением. «Беречь стрим» (§7.4) и строка передачи над стримом. Всё — только связанный ПК (§6.1).
@MainActor
enum PCFilesCenter {
    static let transport = LinkFilesTransport()
    static let transfer = PCFileTransfer(transport: transport)
    static let inbox = PCFileInbox()
    private static let panel = PCFileProgressPanel(transfer: transfer)
    private static var cancellables: Set<AnyCancellable> = []
    private static var guardTimer: Timer?
    /// Идёт стрим (Moonlight; встроенный MU Stream подставляет своё).
    static var streamActive: () -> Bool = { PCDesktopCenter.moonlight.isRunning }
    /// Строка передачи для панели MU Stream (pc-files §6.4); nil — спрятать.
    static var onStreamLine: ((PCFileStreamLine?) -> Void)?

    /// Можно бросать файлы: функция включена, связь есть и ПК принимает файлы.
    static var available: Bool { PCFilesPrefs.isEnabled() && transport.canSend }

    static func start() {
        panel.start()
        startIncoming()
        // Строка передачи над стримом: плашка Mac Utils над Moonlight и панель MU Stream.
        StreamFileLine.shared.onCancel = { transfer.cancel() }
        transfer.objectWillChange
            .receive(on: RunLoop.main)
            .sink { _ in MainActor.assumeIsolated { syncStreamLine() } }
            .store(in: &cancellables)
        // «Беречь стрим» (§7.4): предел скорости файлов — только пока идёт стрим и настройка включена.
        guardTimer?.invalidate()
        guardTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { LinkCenter.client.setStreamGuard(PCFilesPrefs.guardsStream() && streamActive()) }
        }
        PCStatusCenter.monitor.$target
            .receive(on: RunLoop.main)
            .sink { target in MainActor.assumeIsolated { syncShelf(name: target?.name) } }
            .store(in: &cancellables)
        // Подпись цели на полке — на выбранном языке: сменили язык — пересоздать.
        NotificationCenter.default.publisher(for: .appLanguageChanged)
            .receive(on: RunLoop.main)
            .sink { _ in MainActor.assumeIsolated { syncShelf(name: PCStatusCenter.monitor.target?.name) } }
            .store(in: &cancellables)
    }

    static func stop() {
        cancellables.removeAll()
        guardTimer?.invalidate(); guardTimer = nil
        LinkCenter.client.setStreamGuard(false)
        StreamFileLine.shared.line = nil
        DropShelf.shared.extraTarget = nil
    }

    // MARK: - ПК → Mac (§7.3)

    private static func startIncoming() {
        inbox.pcName = { PCStatusCenter.monitor.target?.name ?? LinkCenter.client.pair?.pcName ?? L("ПК") }
        inbox.notify = { notice in
            let urls = notice.reveal
            Toast.show(notice.title, symbol: urls.isEmpty ? "exclamationmark.triangle.fill" : "arrow.down.doc.fill",
                       tint: urls.isEmpty ? .orange : .green,
                       action: urls.isEmpty ? nil : Toast.Action(title: L("Показать в Finder")) { NSWorkspace.shared.activateFileViewerSelecting(urls) },
                       detail: notice.body, duration: 8)
        }
        let state = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mac Utils/mu-link-incoming.json")
        LinkCenter.client.incoming.configure(.init(folder: { PCFilesPrefs.receiveFolderURL() }, enabled: { PCFilesPrefs.receives() },
                                                   stateURL: state)) { event in
            MainActor.assumeIsolated { inbox.handle(Self.map(event)) }
        }
    }

    nonisolated static func map(_ event: LinkFileReceiver.Event) -> PCIncomingEvent {
        switch event {
        case let .progress(batch, name, bytes, total): return .progress(batch: batch, name: name, bytes: bytes, total: total)
        case let .fileDone(batch, url): return .fileDone(batch: batch, url: url)
        case let .finished(batch, urls): return .finished(batch: batch, urls: urls)
        case .waiting(let batch): return .waiting(batch: batch)
        case let .failed(batch, reason): return .failed(batch: batch, reason: reason)
        }
    }

    // MARK: - Над стримом и окно MU Stream (pc-files §6)

    private static func syncStreamLine() {
        // objectWillChange — до изменения: строку берём на следующем шаге.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let line = transfer.streamLine
                StreamFileLine.shared.line = line.map { StreamFileLine.Line(text: $0.text, fraction: $0.fraction, cancellable: $0.cancellable) }
                onStreamLine?(line)
            }
        }
    }

    /// Почему брошенное в окно стрима сейчас не уйдёт; nil — можно.
    static var streamBlocker: PCStreamDrop.Blocker? {
        if !PCFilesPrefs.isEnabled() { return .off }
        if case .online = LinkCenter.client.state {} else { return .noLink }
        if !transport.canSend { return .oldPC }
        if transfer.isActive { return .busy }
        return nil
    }

    /// `files-drag` (pc-files §6.1–6.2): подсказка сразу и уточнённая, когда ПК назвал папку под курсором.
    static func streamHint(count: Int, reply: @escaping @MainActor (_ on: Bool, _ text: String) -> Void) {
        let pc = PCStatusCenter.monitor.target?.name ?? LinkCenter.client.pair?.pcName ?? L("ПК")
        let first = PCStreamDrop.hint(count: count, pcName: pc, place: nil, blocker: streamBlocker)
        reply(first.on, first.text)
        guard first.on, LinkCenter.client.canDropToCursor else { return }
        LinkCenter.client.probeDropTarget { target in
            MainActor.assumeIsolated {
                guard let target else { return }
                let refined = PCStreamDrop.hint(count: count, pcName: pc, place: LinkFilesTransport.place(target), blocker: streamBlocker)
                reply(refined.on, refined.text)
            }
        }
    }

    /// `files-dropped` (pc-files §6.3): решить и отправить. Курсор ПК доходит до точки броска — ждём `settle`.
    /// Возвращает текст отказа (показать человеку) или nil.
    @discardableResult
    static func streamDrop(session: Int?, current: Int?, paths: [String], pointInside: Bool, truncated: Bool) -> String? {
        switch PCStreamDrop.decide(session: session, current: current, paths: paths, pointInside: pointInside, truncated: truncated,
                                   blocker: streamBlocker) {
        case .ignore: return nil
        case .refuse(let text):
            Toast.show(text, symbol: "exclamationmark.triangle.fill", tint: .orange)
            return text
        case let .send(urls, toCursor):
            DispatchQueue.main.asyncAfter(deadline: .now() + PCStreamDrop.settle) {
                MainActor.assumeIsolated { transfer.start(urls, toCursor: toCursor) }
            }
            return nil
        }
    }

    /// Цель на полке — «На <имя ПК>», видна, только когда можно отправлять.
    private static func syncShelf(name: String?) {
        DropShelf.shared.extraTarget = ShelfDropTarget(title: L("На %@", name ?? L("ПК")), subtitle: PCFilePlaces.pcFolder, symbol: "pc",
                                                       isAvailable: { MainActor.assumeIsolated { available } },
                                                       drop: { urls in MainActor.assumeIsolated { transfer.start(urls) } })
    }
}

/// Транспорт `MUPCFiles` → MU Link.
@MainActor
final class LinkFilesTransport: PCFileTransport {
    var canSend: Bool { LinkCenter.client.canSendFiles }

    func send(_ items: [PCFileItem], toCursor: Bool, onEvent: @escaping @MainActor (PCFileEvent) -> Void) -> Bool {
        let linkItems = items.map { LinkFileSender.Item(url: $0.url, name: $0.name, size: $0.size) }
        return LinkCenter.client.files.send(linkItems, toCursor: toCursor) { event in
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
        case .target(let t): return .place(place(t))
        }
    }

    nonisolated static func place(_ target: LinkDropTarget) -> PCDropPlace {
        switch target.kind {
        case .folder: return target.folder.map { .folder($0) } ?? .standard
        case .desktop: return .desktop
        case .default: return .standard
        }
    }
}

/// Зона «Перетащите файлы сюда» во вкладке «ПК»: следит за связью MU Link.
struct PCFilesPanelBlock: View {
    @ObservedObject var client: LinkClient
    @ObservedObject var transfer: PCFileTransfer
    @AppStorage(PCFilesPrefs.enabled) private var enabled = true

    var body: some View {
        if enabled {
            PCFileDropZone(transfer: transfer, available: client.canSendFiles)
        }
    }
}
