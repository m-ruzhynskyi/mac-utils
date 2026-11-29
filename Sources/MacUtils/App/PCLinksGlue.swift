import AppKit
import Combine
import MUCore
import MULink
import MUMoonlightKeys
import MUPCClipboard
import MUPCLinks

/// Ссылки Mac → ПК (MOON-5): MU Link ↔ `PCLinkService`, ⌥⌘O на выделенной ссылке и служба macOS «Открыть на ПК»
/// (контекстное меню выделенного текста и ссылок → «Службы»). Без связанного ПК ⌥⌘O не перехватывается.
@MainActor
enum PCLinksGlue {
    private static var subscription: AnyCancellable?
    private static var hotKeyOn = false
    private static let provider = PCLinksServiceProvider()

    static func start(client: LinkClient = LinkCenter.client, service: PCLinkService = .shared) {
        guard subscription == nil else { return }
        service.send = { url in result(await client.openURL(url)) }
        NSApp.servicesProvider = provider
        subscription = Publishers.CombineLatest3(client.$pair, client.$state, client.$capabilities).receive(on: DispatchQueue.main)
            .sink { pair, state, _ in
                MainActor.assumeIsolated {
                    let online: Bool
                    if case .online = state { online = true } else { online = false }
                    service.update(linked: pair != nil, online: online)
                    syncHotKey()
                }
            }
    }

    /// ⌥⌘O — только пока функция доступна (включена и ПК связан): иначе сочетание остаётся программам.
    static func syncHotKey(service: PCLinkService = .shared) {
        let want = service.available
        guard want != hotKeyOn else { return }
        hotKeyOn = want
        if want {
            let combo = HotKeyRegistry.combo(for: .openOnPC)
            _ = HotKeyCenter.shared.register(id: HotKeyAction.openOnPC.hotKeyID, keyCode: combo.keyCode, modifiers: combo.modifiers) {
                AppAction(hotKey: .openOnPC).run()
            }
        } else {
            HotKeyCenter.shared.unregister(id: HotKeyAction.openOnPC.hotKeyID)
        }
    }

    /// Сочетание: выделенная ссылка (Accessibility, иначе ⌘C с возвратом буфера) → ПК.
    static func openSelection(service: PCLinkService = .shared) {
        Task { @MainActor in
            var text = SelectedText.viaAX()
            if text?.isEmpty ?? true {
                // Впереди Moonlight: ⌘C ушёл бы в стрим (на ПК — копирование или Win+C) — не копируем (ревью #238, п. 1).
                if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == MoonlightKeys.bundleID {
                    service.toast(PCLinksCopy.selectOnMac, false, nil)
                    return
                }
                // Временный ⌘C меняет буфер Mac — общий буфер эти изменения на ПК не шлёт (ревью #238, п. 2).
                text = await PCClipboardService.shared.suspend { await SelectedText.viaCopy() }
            }
            await service.open(text ?? "")
        }
    }

    static func result(_ r: LinkClient.CommandResult) -> PCLinkSendResult {
        switch r {
        case .done, .superseded: return .done
        case .notConnected: return .notConnected
        case .unsupported: return .unsupported
        case .noAnswer: return .noAnswer
        case .failed(let why): return .failed(why)
        }
    }
}

/// Служба macOS «Открыть на ПК» (`NSServices` в Info.plist): выделенный текст или ссылка из любой программы.
final class PCLinksServiceProvider: NSObject {
    @objc func openOnPC(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let text = pboard.string(forType: .URL) ?? pboard.string(forType: .string) ?? ""
        Task { @MainActor in await PCLinkService.shared.open(text) }
    }
}
