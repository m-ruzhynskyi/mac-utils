import AppKit
import Combine
import MULink
import MUMoonlightKeys
import MUMoonlightStream
import MUPCClipboard
import MUPCDesktop

/// Общий буфер Mac ↔ ПК (MOON-1): MU Link ↔ `PCClipboardService`. Модуль `MUPCClipboard` от MU Link не зависит.
/// «Пока открыт стрим» — пока запущен Moonlight (запуск и выход — по уведомлениям NSWorkspace, без опроса) или ПК открыт
/// во встроенном MU Stream (`StreamComponent`: состояние сеанса — по его `@Published`). С 1.19 стрим по умолчанию идёт через
/// MU Stream: без него буфер «пока открыт стрим» молчал в обе стороны (clip-1222). Стрим — только основного ПК
/// (`DesktopSession.activeIsMain`): открыт «Рабочий стол» другого ПК из вкладки «ПК» — буфер с ПК пары MU Link не включаем,
/// на тот ПК человек сейчас не смотрит.
@MainActor
enum PCClipboardGlue {
    private static var subscription: AnyCancellable?
    private static var observers: [NSObjectProtocol] = []
    private static var moonlightRunning = false

    /// `isMain`/`mainChanges` — стрим основного ПК и его перемены (nil — `PCDesktopCenter.session`); `pcReady` nil —
    /// `client.canSyncClipboard`. Параметры — ради тестов.
    static func start(client: LinkClient = LinkCenter.client, service: PCClipboardService = .shared,
                      stream: StreamComponent = PCDesktopCenter.component,
                      isMain: (@MainActor () -> Bool)? = nil, mainChanges: AnyPublisher<Void, Never>? = nil,
                      pcReady: (@MainActor () -> Bool)? = nil) {
        guard subscription == nil else { return }
        let isMain = isMain ?? { PCDesktopCenter.session.activeIsMain }
        let mainChanges = mainChanges ?? PCDesktopCenter.session.$activeTarget.map { _ in () }.eraseToAnyPublisher()
        let ready = pcReady ?? { client.canSyncClipboard }
        let refresh = {
            service.update(pcReady: ready(),
                           streamOpen: streamOpen(moonlight: moonlightRunning, builtin: stream.isSessionActive, isMain: isMain()),
                           viaRDP: client.clipboardViaRDP)
        }
        service.setSync = { on, secrets in client.setClipSync(on: on, secrets: secrets) }
        service.sendText = { text in errorCode(await client.sendClipText(text)) }
        service.sendImage = { png, width, height in errorCode(await client.sendClipImage(png: png, width: width, height: height)) }
        // Входящее с ПК — на очереди клиента: буфер Mac — на главном потоке, ответ `ack` — обратно.
        client.onClipText = { text, reply in
            DispatchQueue.main.async { MainActor.assumeIsolated { reply(service.receiveText(text)) } }
        }
        client.onClipImage = { png, reply in
            DispatchQueue.main.async { MainActor.assumeIsolated { reply(service.receiveImage(png)) } }
        }

        moonlightRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: MoonlightKeys.bundleID).isEmpty
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let bundle = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                guard bundle == MoonlightKeys.bundleID else { return }
                MainActor.assumeIsolated {
                    moonlightRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: MoonlightKeys.bundleID)
                        .filter { !$0.isTerminated }.isEmpty
                    refresh()
                }
            })
        }
        // `status` — ради §6.6 `clipboardViaRdp`: RDP с этого Mac переносит буфер сам, общий — на паузе (этап ③).
        // Сеанс MU Stream (`sessionChanges` — всё, из чего `isSessionActive`) и чей стрим (`mainChanges`).
        // Значения читаются после доставки на главный поток: `@Published` шлёт до записи.
        let changes: [AnyPublisher<Void, Never>] = [
            client.$state.map { _ in () }.eraseToAnyPublisher(), client.$capabilities.map { _ in () }.eraseToAnyPublisher(),
            client.$status.map { _ in () }.eraseToAnyPublisher(), stream.sessionChanges, mainChanges,
        ]
        subscription = Publishers.MergeMany(changes)
            .receive(on: DispatchQueue.main)
            .sink { _ in MainActor.assumeIsolated { refresh() } }
    }

    /// Снять подписки (тесты): следующий `start` подписывается заново.
    static func stop() {
        subscription?.cancel(); subscription = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
    }

    /// «Стрим открыт» для режима «пока открыт стрим»: Moonlight запущен или ПК открыт во встроенном MU Stream —
    /// и это стрим основного ПК (другой ПК из вкладки «ПК» — нет).
    nonisolated static func streamOpen(moonlight: Bool, builtin: Bool, isMain: Bool) -> Bool { (moonlight || builtin) && isMain }

    /// Итог команды → код для сервиса: nil — ПК положил; "not-connected" — ждать возвращения ПК.
    static func errorCode(_ r: LinkClient.CommandResult) -> String? {
        switch r {
        case .done, .superseded: return nil
        case .notConnected: return "not-connected"
        case .noAnswer: return "no-answer"
        case .unsupported: return "unsupported"
        case .failed(let why): return why
        }
    }
}
