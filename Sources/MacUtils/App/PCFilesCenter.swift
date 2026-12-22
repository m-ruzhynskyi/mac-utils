import AppKit
import Combine
import MUCore
import MUDropShelf
import MUL10n
import MUDesign
import MULink
import MUMoonlightStream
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
    /// Уведомление «Получаю с ПК… · Отменить» (номер `Toast`), когда стрима нет.
    private static var inboxToast: Int?
    private static var inboxToastShown: TimeInterval = 0
    /// Идёт стрим: Moonlight или сеанс встроенного MU Stream.
    static var streamActive: () -> Bool = { PCDesktopCenter.moonlight.isRunning || PCDesktopCenter.component.isSessionActive }
    /// Файлы в окне MU Stream (pc-files §6): подсказка, папка под курсором ПК, бросок, строка на панели сеанса.
    static let stream = PCStreamFiles(hooks: .init(
        session: { PCDesktopCenter.component.currentSession },
        blocker: { streamBlocker },
        canProbe: { LinkCenter.client.canDropToCursor },
        pcName: { LinkCenter.client.pair?.displayName ?? L("ПК") },
        probe: { drag, done in
            LinkCenter.client.probeDropTarget(drag: drag) { target in
                MainActor.assumeIsolated { done(target.map(LinkFilesTransport.place)) }
            }
        },
        target: { on, text in _ = PCDesktopCenter.component.sendFilesTarget(on: on, text: text) },
        progress: { text, fraction, cancel in _ = PCDesktopCenter.component.sendFilesProgress(text, fraction: fraction, cancel: cancel) },
        start: { urls, drag in transfer.start(urls, drag: drag) },
        cancel: { cancelStreamLine() },
        refuse: { Toast.show($0, symbol: "exclamationmark.triangle.fill", tint: .orange) }))

    /// Почему брошенное в окно стрима сейчас не уйдёт; nil — можно.
    static var streamBlocker: PCStreamDrop.Blocker? {
        if !PCFilesPrefs.isEnabled() { return .off }
        if case .online = LinkCenter.client.state {} else { return .noLink }
        if !transport.canSend { return .oldPC }
        if !streamIsFilesPC { return .otherPC(LinkCenter.client.pair?.displayName ?? L("ПК")) }
        if transfer.isActive { return .busy }
        return nil
    }

    /// В стриме — ПК, куда уходят файлы (`LinkCenter.client`, первый ПК MU Link), а не другой ПК из вкладки «ПК».
    /// Адрес стрима не нашёлся в списке ПК — не мешаем: скорее это тот же ПК под другим адресом, а ПК сам проверит,
    /// что стрим идёт с этого Mac (§7.2), и без этого положит в «С Mac».
    static var streamIsFilesPC: Bool {
        guard let active = PCDesktopCenter.session.activeTarget else { return true }
        let id = PCPanelRules.rosterPC(PCRemoteCenter.model.pcs, host: active.host,
                                       aliases: PCStatusCenter.monitor.aliases(of: active.host))
        return id == nil || id == LinkRoster.mainID
    }

    /// «Отменить» над стримом: отправку, а нет её — приём.
    private static func cancelStreamLine() { transfer.streamLine != nil ? transfer.cancel() : inbox.cancel() }

    /// Можно бросать файлы: функция включена, связь есть и ПК принимает файлы.
    static var available: Bool { PCFilesPrefs.isEnabled() && transport.canSend }

    static func start() {
        panel.start()
        startIncoming()
        // Строка передачи над стримом: плашка Mac Utils над Moonlight и панель MU Stream.
        StreamFileLine.shared.onCancel = { cancelStreamLine() }
        startStreamWindow()
        transfer.objectWillChange.merge(with: inbox.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { _ in MainActor.assumeIsolated { syncStreamLine() } }
            .store(in: &cancellables)
        // «Беречь стрим» (§7.4): предел скорости файлов — только пока идёт стрим и настройка включена.
        guardTimer?.invalidate()
        guardTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { LinkCenter.client.setStreamGuard(PCFilesPrefs.guardsStream() && streamActive()) }
        }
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
        guardTimer?.invalidate(); guardTimer = nil
        LinkCenter.client.setStreamGuard(false)
        StreamFileLine.shared.line = nil
        PCDesktopCenter.component.onFiles = nil
        stream.reset()
        DropShelf.shared.extraTarget = nil
    }

    // MARK: - Окно MU Stream (§6)

    private static func startStreamWindow() {
        let component = PCDesktopCenter.component
        component.onFiles = { event, session in
            switch event {
            case let .filesDrag(phase, count, point):
                let p: PCStreamFiles.Phase = switch phase { case .enter: .enter; case .move: .move; case .exit: .exit }
                stream.dragged(session: session, phase: p, count: count, inside: point != nil)
            case let .filesDropped(paths, point, truncated):
                stream.dropped(session: session, paths: paths, inside: point != nil, truncated: truncated)
            case .filesCancel:
                stream.cancelRequested(session: session)
            default: break
            }
        }
        // «Беречь стрим» под MU Stream (§7.4): потери кадров из `stats` — в pacer MU Link.
        component.$stats
            .compactMap { $0 }
            .receive(on: RunLoop.main)
            .sink { stats in LinkCenter.client.noteStreamLoss(stats.lossPercent) }
            .store(in: &cancellables)
        // Сеанс закончился — перетаскивание и строка панели принадлежали ему.
        component.$state
            .receive(on: RunLoop.main)
            .sink { state in MainActor.assumeIsolated { if !state.isActive { stream.reset() } else { syncStreamLine() } } }
            .store(in: &cancellables)
    }

    // MARK: - ПК → Mac (§7.3)

    private static func startIncoming() {
        // Файлы приходят от `LinkCenter.client` — и имя его ПК (монитор может следить за другим, pc-row-fix3).
        inbox.pcName = { LinkCenter.client.pair?.displayName ?? L("ПК") }
        inbox.onCancel = { LinkCenter.client.incoming.cancelIncoming() }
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
                // Над стримом — отправка, а нет её — приём (у обоих «Отменить»).
                let line = transfer.streamLine ?? inbox.line
                StreamFileLine.shared.line = line.map { StreamFileLine.Line(text: $0.text, fraction: $0.fraction, cancellable: $0.cancellable) }
                if PCDesktopCenter.component.isSessionActive { stream.line(line) }
                syncInboxToast()
            }
        }
    }

    /// Приём без стрима — или в стриме, когда строку над ним заняла отправка: строка в уведомлении с «Отменить», если идёт
    /// дольше секунды (короткий файл — сразу «Получено»).
    private static func syncInboxToast() {
        guard let line = inbox.line, !streamActive() || transfer.streamLine != nil else {
            if let token = inboxToast { Toast.dismiss(token: token); inboxToast = nil }
            if inbox.line == nil { inboxToastShown = 0 }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let token = inboxToast {
            // Не чаще двух раз в секунду.
            guard now - inboxToastShown >= 0.5 else { return }
            inboxToastShown = now
            Toast.updateText(line.text, token: token)
            return
        }
        if inboxToastShown == 0 { inboxToastShown = now }
        guard now - inboxToastShown >= 1 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.05) { MainActor.assumeIsolated { syncInboxToast() } }
            return
        }
        inboxToastShown = now
        inboxToast = Toast.show(line.text, symbol: "arrow.down.doc", tint: .accentColor,
                                action: Toast.Action(title: L("Отменить")) { inbox.cancel() }, sticky: true)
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
    private let client: LinkClient
    init(client: LinkClient? = nil) { self.client = client ?? LinkCenter.client }

    var canSend: Bool { client.canSendFiles }

    func bind(batch: String, drag: String, onPlace: @escaping @MainActor (PCDropPlace?) -> Void) {
        client.bindDropTarget(batch: batch, drag: drag) { target in
            MainActor.assumeIsolated { onPlace(target.map(Self.place)) }
        }
    }

    func send(_ items: [PCFileItem], batch: String?, onEvent: @escaping @MainActor (PCFileEvent) -> Void) -> Bool {
        let linkItems = items.map { LinkFileSender.Item(url: $0.url, name: $0.name, size: $0.size) }
        return client.files.send(linkItems, batch: batch) { event in
            let mapped = Self.map(event)
            DispatchQueue.main.async { MainActor.assumeIsolated { onEvent(mapped) } }
        }
    }

    func cancel() { client.files.cancel() }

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
