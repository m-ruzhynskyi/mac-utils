import AppKit
import ImageIO
import MUCore

/// Буфер Mac — за протоколом, чтобы логику проверять без настоящего буфера.
@MainActor
package protocol PCPasteboard: AnyObject {
    var changeCount: Int { get }
    var types: [String] { get }
    func readText() -> String?
    /// PNG и размер в пикселях (TIFF из буфера перекодируется).
    func readImagePNG() -> (png: Data, width: Int, height: Int)?
    /// Записать с ПК (со своим типом); вернуть новый `changeCount`.
    func write(text: String) -> Int
    func write(png: Data) -> Int?
}

/// Общий буфер Mac ↔ ПК (MOON-1): Mac решает, когда синхронизировать (по умолчанию — пока открыт стрим), смотрит
/// `changeCount` только пока синхронизация активна, ждёт 300 мс, отсекает пароли и своё, шлёт через MU Link
/// (приложение даёт `sendText` / `sendImage`). Буфер не держит. Пришедшее с ПК — в буфер Mac со своим типом.
@MainActor
package final class PCClipboardService: ObservableObject {
    package static let shared = PCClipboardService(pasteboard: SystemPasteboard())

    /// Синхронизация сейчас идёт (для страницы и строки меню).
    @Published package private(set) var active = false
    /// Буфер переносит RDP с этого Mac (§6.6 `clipboardViaRdp`): общий буфер MU Link на паузе, в меню — «Буфер — через RDP».
    @Published package private(set) var viaRDP = false
    /// «Буфер с ПК»: последние 3 пришедших с ПК.
    @Published package private(set) var recent: [PCClipEntry] = []

    /// Текст → ПК. nil — ПК положил; "not-connected" — нет связи (останется последним до возвращения ПК).
    package var sendText: (String) async -> String? = { _ in "not-connected" }
    package var sendImage: (Data, Int, Int) async -> String? = { _, _, _ in "not-connected" }
    /// `clip-sync` для ПК.
    package var setSync: (Bool, Bool) -> Void = { _, _ in }

    private let pasteboard: PCPasteboard
    private let defaults: UserDefaults
    private var loop = PCClipLoopGuard()
    private var debouncer = PCClipDebouncer()
    private var lastSeen: Int
    private var pending: PCClipItem?
    private var sending = false
    private var poller: Timer?
    private var pcReady = false
    private var streamOpen = false
    private var syncSent: (on: Bool, secrets: Bool)?
    private var suspended = false

    package init(pasteboard: PCPasteboard, defaults: UserDefaults = .standard) {
        self.pasteboard = pasteboard
        self.defaults = defaults
        lastSeen = pasteboard.changeCount
    }

    package var enabled: Bool { defaults.object(forKey: Pref.pcClipboard) as? Bool ?? true }
    package var always: Bool { defaults.bool(forKey: Pref.pcClipboardAlways) }
    /// «Не передавать пароли» включено (по умолчанию).
    package var keepPasswords: Bool { defaults.object(forKey: Pref.pcClipboardKeepPasswords) as? Bool ?? true }

    /// Связь с ПК, стрим и RDP: от приложения.
    /// `viaRDP` — буфер переносит RDP: Mac свой буфер не шлёт (ПК тоже — сам, §6.6), `clip-sync` не меняется: RDP закрыли —
    /// общий буфер снова работает по последнему `clip-sync`. Копия, ждавшая отправки, не нужна — её принёс RDP.
    package func update(pcReady: Bool, streamOpen: Bool, viaRDP: Bool = false) {
        let cameOnline = pcReady && !self.pcReady
        self.pcReady = pcReady
        self.streamOpen = streamOpen
        if viaRDP != self.viaRDP {
            self.viaRDP = viaRDP
            if viaRDP { pending = nil }
            Log.moonlight.info("буфер с ПК: \(viaRDP ? "через RDP — пауза" : "RDP закрыт — снова свой", privacy: .public)")
        }
        if cameOnline { syncSent = nil }
        apply()
        if cameOnline, active, pending != nil { Task { await flush() } }
    }

    /// Настройки на странице изменились.
    package func settingsChanged() { apply() }

    private func apply() {
        let now = PCClipRules.isActive(enabled: enabled, always: always, streamOpen: streamOpen, pcReady: pcReady) && !viaRDP
        let wanted = (on: PCClipRules.isActive(enabled: enabled, always: always, streamOpen: streamOpen, pcReady: true), secrets: !keepPasswords)
        if pcReady, syncSent.map({ $0 != wanted }) ?? true {
            syncSent = wanted
            setSync(wanted.on, wanted.secrets)
        }
        guard now != active else { return }
        active = now
        Log.moonlight.info("буфер с ПК: \(now ? "вкл" : "выкл", privacy: .public)")
        if now {
            // Что лежало в буфере до включения — не отправляем: только новые копирования.
            lastSeen = pasteboard.changeCount
            let timer = Timer(timeInterval: PCClipRules.pollInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll(now: Date()) }
            }
            RunLoop.main.add(timer, forMode: .common)
            poller = timer
        } else {
            poller?.invalidate(); poller = nil
            debouncer.cancel()
            if !enabled { pending = nil }
        }
    }

    /// Шаг наблюдения (раз в 0,25 с): `changeCount` изменился — через 300 мс тишины прочитать и отправить.
    package func poll(now: Date) {
        let count = pasteboard.changeCount
        if suspended { lastSeen = count; debouncer.cancel(); return }
        if count != lastSeen {
            lastSeen = count
            if loop.isOwn(changeCount: count) { return }
            debouncer.note(at: now)
        }
        if debouncer.fire(at: now) { capture() }
    }

    /// Mac Utils сам ненадолго берёт буфер (⌘C с возвратом прежнего, `SelectedText.viaCopy`): эти изменения не отправлять.
    package func suspend<T>(during work: () async -> T) async -> T {
        suspended = true
        let result = await work()
        lastSeen = pasteboard.changeCount
        debouncer.cancel()
        suspended = false
        return result
    }

    /// Снимок Mac Utils поверх Moonlight уже ушёл на ПК (§6.2) — это изменение буфера не повторять.
    package func skipCurrentChange() { loop.skip(changeCount: pasteboard.changeCount) }

    private func capture() {
        guard active else { return }
        let count = pasteboard.changeCount
        if loop.isOwn(changeCount: count) { return }
        let item: PCClipItem
        switch PCClipKind.classify(pasteboard.types, sendSecrets: !keepPasswords) {
        case .ours, .skip: return
        case .concealed:
            Log.moonlight.info("буфер с ПК: скрытое (пароль) — на ПК не уходит")
            return
        case .text:
            guard let text = pasteboard.readText() else { return }
            item = .text(text)
        case .image:
            guard let image = pasteboard.readImagePNG() else { return }
            item = .image(png: image.png, width: image.width, height: image.height)
        }
        if let problem = item.problem {
            Log.moonlight.info("буфер с ПК: не отправлено — \(String(describing: problem), privacy: .public)")
            return
        }
        // Пришло с ПК и записано нами — обратно не шлём, даже если тип потерялся.
        if loop.isEcho(hash: item.hash) { return }
        pending = item
        Task { await flush() }
    }

    /// Отправить последнее неотправленное. Нет связи — останется до возвращения ПК (только последнее).
    package func flush() async {
        guard !sending, let item = pending, active else { return }
        sending = true
        let error: String?
        switch item {
        case .text(let text): error = await sendText(text)
        case let .image(png, w, h): error = await sendImage(png, w, h)
        }
        sending = false
        if pending == item, error != "not-connected" { pending = nil }
        Log.moonlight.info("буфер с ПК: \(item.isImage ? "картинка" : "текст", privacy: .public) → ПК: \(error ?? "ок", privacy: .public)")
        if let next = pending, next != item { await flush() }
    }

    /// Текст с ПК → буфер Mac. nil — записано, иначе код для `ack`.
    package func receiveText(_ text: String) -> String? {
        guard active else { return "off" }
        guard text.utf8.count <= PCClipRules.maxTextBytes else { return "too-large" }
        let count = pasteboard.write(text: text)
        loop.wrote(hash: PCClipRules.sha256(text), changeCount: count)
        lastSeen = count
        note(.text(text))
        return nil
    }

    /// Картинка с ПК (PNG проверен MU Link) → буфер Mac.
    package func receiveImage(_ png: Data) -> String? {
        guard active else { return "off" }
        guard png.count <= PCClipRules.maxImageBytes else { return "too-large" }
        // Настоящий размер — из заголовка PNG, без распаковки: объявленным width/height не верим (ревью #236, п. 3).
        guard let size = PCClipImage.size(png) else { return "bad-image" }
        guard size.width <= PCClipImage.maxSide, size.height <= PCClipImage.maxSide else { return "too-large" }
        guard let count = pasteboard.write(png: png) else { return "bad-image" }
        loop.wrote(hash: PCClipRules.sha256(png), changeCount: count)
        lastSeen = count
        note(.image(png: png, width: size.width, height: size.height))
        return nil
    }

    private func note(_ item: PCClipItem) {
        recent = PCClipEntry.pushed(recent, .of(item, at: Date()))
        Log.moonlight.info("буфер с ПК: \(item.isImage ? "картинка" : "текст", privacy: .public) с ПК — в буфере Mac")
    }

    /// Тесты: синхронизация включена без таймера.
    package func stopPollingForTests() { poller?.invalidate(); poller = nil }
}

/// Размер картинки по заголовку (ImageIO, без распаковки пикселей).
package enum PCClipImage {
    package static let maxSide = 16_384

    package static func size(_ data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0
        else { return nil }
        return (w, h)
    }
}

private extension PCClipItem {
    var isImage: Bool { if case .image = self { return true } else { return false } }
}

/// Настоящий буфер Mac.
@MainActor
final class SystemPasteboard: PCPasteboard {
    private var pb: NSPasteboard { .general }
    var changeCount: Int { pb.changeCount }
    var types: [String] { pb.types?.map(\.rawValue) ?? [] }
    func readText() -> String? { pb.string(forType: .string) }

    func readImagePNG() -> (png: Data, width: Int, height: Int)? {
        if let png = pb.data(forType: .png), let rep = NSBitmapImageRep(data: png) { return (png, rep.pixelsWide, rep.pixelsHigh) }
        guard let tiff = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return (png, rep.pixelsWide, rep.pixelsHigh)
    }

    func write(text: String) -> Int {
        pb.clearContents()
        pb.declareTypes([.string, NSPasteboard.PasteboardType(PCClipRules.ownType)], owner: nil)
        pb.setString(text, forType: .string)
        pb.setData(Data(), forType: NSPasteboard.PasteboardType(PCClipRules.ownType))
        return pb.changeCount
    }

    /// Только PNG: без распаковки в TIFF (большая картинка — гигабайты на главном потоке). Размер проверен заранее.
    func write(png: Data) -> Int? {
        guard PCClipImage.size(png) != nil else { return nil }
        pb.clearContents()
        pb.declareTypes([.png, NSPasteboard.PasteboardType(PCClipRules.ownType)], owner: nil)
        pb.setData(png, forType: .png)
        pb.setData(Data(), forType: NSPasteboard.PasteboardType(PCClipRules.ownType))
        return pb.changeCount
    }
}
