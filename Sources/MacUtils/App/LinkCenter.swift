import AppKit
import Foundation
import MUCore
import CoreGraphics
import MUDesign
import MULink
import MUPCStatus
import MUScreenShare
import SystemConfiguration

/// MU Link в приложении: один клиент на весь Mac Utils. Ключ устройства — отдельный (`identity`); ключом трансляции
/// `ShareIdentity` подписываются только пары, связанные до протокола v2, пока ПК не принял новый ключ.
/// Пара хранится в `~/Library/Application Support/Mac Utils/mu-link.json`. Без пары в сеть не ходит.
@MainActor
enum LinkCenter {
    /// `~/Library/Application Support/Mac Utils/mu-link-identity.key` (0600) — один на все ПК.
    static let identity: LinkIdentity = {
        let store = FileKeyStore(url: FileKeyStore.standard.url.deletingLastPathComponent().appendingPathComponent("mu-link-identity.key"))
        return LinkIdentity(load: { try store.load() }, save: { try store.save($0) }, log: { Log.link.error("\($0, privacy: .public)") })
    }()

    static let client = LinkClient(signer: ShareIdentitySigner(), identity: identity, storage: FileLinkPairStorage.standard,
                                   appVersion: appVersion, macName: macName)

    private static var wakeObserver: NSObjectProtocol?

    static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    /// Имя компьютера (как в «Общий доступ»). Уходит только на ПК, чья подпись уже проверена (`auth`/`pair`).
    /// `SCDynamicStoreCopyComputerName` — быстро и без сети, в отличие от `Host.current()` (секунды на разрешение имён).
    static var macName: String {
        let name = (SCDynamicStoreCopyComputerName(nil, nil) as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Mac" : name
    }

    /// Запуск приложения: держать связь, если ПК уже связан. После сна — сразу повтор.
    static func start() {
        client.start()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { client.retryNow() }
        }
    }

    static func stop() {
        client.stop()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    /// `--mu-link-selftest`: двойник ПК на 127.0.0.1, сопряжение, пульс, status, отказ чужому, обрыв и переподключение.
    /// Пара — в памяти, настоящая не трогается. Итог — в журнал, затем выход.
    static func runSelfTestIfRequested() {
        guard CommandLine.arguments.contains(LinkSelfTest.flag) else { return }
        Task { @MainActor in
            let steps = await LinkSelfTest.run(signer: ShareIdentitySigner(), appVersion: appVersion, macName: macName,
                                               log: { Log.link.info("\($0, privacy: .public)") })
            Log.link.info("самопроверка: выход (\(steps.filter(\.ok).count, privacy: .public)/\(steps.count, privacy: .public) ok)")
            AppTermination.terminate()
        }
    }
}

/// Снимок экрана Mac Utils поверх Moonlight → буфер ПК (MU Link, протокол §6.2). Буфер Mac — как всегда, это делает
/// сам снимок. Соответствие `PCClipboardSink` (MOON-2) — в `MoonlightKeysGlue.swift`, подключение — в AppDelegate.
@MainActor
final class LinkPCClipboard {
    static let shared = LinkPCClipboard()

    /// На связи с ПК, и ПК принимает картинки (`clip-image` в его caps).
    var isLinked: Bool { LinkCenter.client.canSendClipImage }

    /// Отправить снимок. Тост «Скопировано на Mac и на ПК» показывает снимок сразу; если до ПК не дошло — второй тост с причиной.
    func sendImage(_ image: CGImage) {
        let takenAt = Date()
        let box = UncheckedSendable(image)
        Task.detached(priority: .userInitiated) {
            // PNG большого экрана кодируется сотни миллисекунд — не на главном потоке.
            guard let png = LinkClipImage.png(from: box.value) else {
                await MainActor.run { _ = Toast.show(L("Снимок не закодировался для ПК — он только в буфере Mac"), symbol: "exclamationmark.triangle.fill", tint: .orange) }
                return
            }
            let result = await LinkCenter.client.sendClipImage(png: png, width: box.value.width, height: box.value.height, takenAt: takenAt)
            guard let problem = result.clipImageProblem else { return }
            await MainActor.run { _ = Toast.show(problem, symbol: "exclamationmark.triangle.fill", tint: .orange) }
        }
    }
}

/// Ключ трансляции как ключ устройства MU Link (подписывает только строки `mu-link/1` и `mac-auth` v2).
struct ShareIdentitySigner: LinkSigner {
    /// false — ключ живёт только в памяти (нет доступа к файлу ключа): связывать нельзя, пара сломалась бы после перезапуска.
    /// С протоколом v2 новая пара — на отдельном ключе; хватает того, что сохраняется хотя бы он.
    static var isPersistent: Bool { LinkCenter.identity.signer != nil || ShareIdentity.shared.isPersistent }
    var publicKey: String { ShareIdentity.shared.publicKey }
    func sign(link message: String) -> String { ShareIdentity.shared.sign(link: message) }
    func sign(linkV2 message: Data) -> Data? { ShareIdentity.shared.sign(linkV2: message) }
}

/// Адрес ПК из Moonlight-qt: чтение — `MoonlightPrefs` (MUPCStatus), только ключи адреса хостов, никогда — сертификаты
/// и ключи пары. Предпочтение — адресу Tailscale (100.64.0.0/10).
enum MoonlightHosts {
    static func defaultAddress() -> String? { MoonlightPrefs.defaultHost()?.address }
}
