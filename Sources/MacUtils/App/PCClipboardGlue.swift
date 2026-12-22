import AppKit
import Combine
import MULink
import MUMoonlightKeys
import MUMoonlightStream
import MUPCClipboard

/// Общий буфер Mac ↔ ПК (MOON-1): MU Link ↔ `PCClipboardService`. Модуль `MUPCClipboard` от MU Link не зависит.
/// «Пока открыт стрим» — пока запущен Moonlight (запуск и выход — по уведомлениям NSWorkspace, без опроса) или ПК открыт
/// во встроенном MU Stream (`StreamComponent`: состояние сеанса — по его `@Published`). С 1.19 стрим по умолчанию идёт через
/// MU Stream: без него буфер «пока открыт стрим» молчал в обе стороны (clip-1222).
@MainActor
enum PCClipboardGlue {
    private static var subscription: AnyCancellable?
    private static var observers: [NSObjectProtocol] = []
    private static var moonlightRunning = false

    static func start(client: LinkClient = LinkCenter.client, service: PCClipboardService = .shared,
                      stream: StreamComponent = PCDesktopCenter.component) {
        guard subscription == nil else { return }
        let refresh = {
            service.update(pcReady: client.canSyncClipboard,
                           streamOpen: streamOpen(moonlight: moonlightRunning, builtin: stream.isSessionActive),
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
        // Сеанс MU Stream: подключение, идёт, закрыт (`state`), процесс жив (`isRunning`) — то, из чего `isSessionActive`.
        // Значение читается после доставки на главный поток: `@Published` шлёт до записи.
        let builtin = Publishers.CombineLatest(stream.$state.map { _ in () }, stream.$isRunning.map { _ in () }).map { _ in () }
        subscription = Publishers.CombineLatest4(client.$state.map { _ in () }, client.$capabilities.map { _ in () },
                                                 client.$status.map { _ in () }, builtin)
            .receive(on: DispatchQueue.main)
            .sink { _ in MainActor.assumeIsolated { refresh() } }
    }

    /// «Стрим открыт» для режима «пока открыт стрим»: Moonlight запущен или ПК открыт во встроенном MU Stream.
    nonisolated static func streamOpen(moonlight: Bool, builtin: Bool) -> Bool { moonlight || builtin }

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
