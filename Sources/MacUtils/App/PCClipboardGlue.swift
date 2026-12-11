import AppKit
import Combine
import MULink
import MUMoonlightKeys
import MUPCClipboard

/// Общий буфер Mac ↔ ПК (MOON-1): MU Link ↔ `PCClipboardService`. Модуль `MUPCClipboard` от MU Link не зависит.
/// «Пока открыт стрим» — пока запущен Moonlight (запуск и выход — по уведомлениям NSWorkspace, без опроса).
@MainActor
enum PCClipboardGlue {
    private static var subscription: AnyCancellable?
    private static var observers: [NSObjectProtocol] = []
    private static var moonlightRunning = false

    static func start(client: LinkClient = LinkCenter.client, service: PCClipboardService = .shared) {
        guard subscription == nil else { return }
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
                    service.update(pcReady: client.canSyncClipboard, streamOpen: moonlightRunning, viaRDP: client.clipboardViaRDP)
                }
            })
        }
        // `status` — ради §6.6 `clipboardViaRdp`: RDP с этого Mac переносит буфер сам, общий — на паузе (этап ③).
        subscription = Publishers.CombineLatest3(client.$state, client.$capabilities, client.$status).receive(on: DispatchQueue.main)
            .sink { _, _, _ in
                MainActor.assumeIsolated {
                    service.update(pcReady: client.canSyncClipboard, streamOpen: moonlightRunning, viaRDP: client.clipboardViaRDP)
                }
            }
    }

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
