import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import Vision
import MUCore
import MUDesign

/// «Снимок»: собственная утилита скриншотов по мотивам macshot.
///   ⌘⇧X  — выделить область (или кликнуть по окну), разметить, скопировать / сохранить.
///   ⌘⇧⌥X — выделить область и сразу распознать в ней текст (OCR) в буфер обмена.
@MainActor
package final class ScreenshotService: ObservableObject {
    package static let shared = ScreenshotService()

    package enum Mode { case edit, ocr }

    @Published package private(set) var isRunning = false

    private var windows: [CaptureWindow] = []
    /// Когда начался захват экрана; nil — не идёт. Номер отличает захват от сброшенного зависшего.
    private var capturingSince: Date?
    private var captureGeneration = 0
    /// Перехват клавиш на время снимка: оверлей фонового приложения не всегда
    /// становится ключевым окном, поэтому клавиши ловятся независимо от фокуса.
    private var keyTap: EventTap?

    /// Захват всех экранов (для тестов — подмена): он идёт до показа оверлея, тот только показывает готовые кадры.
    package var grab: ([CGWindowID]) async throws -> [ScreenShot] = { try await ScreenGrabber.captureAllScreens(excluding: $0) }
    /// Разрешение «Запись экрана» (для тестов — подмена).
    package var mayCapture: () -> Bool = { Permissions.screenRecording }

    /// Открыт оверлей снимка. Mac Utils при этом не активируется — впереди остаётся прошлая программа (Moonlight),
    /// поэтому перехват клавиш Moonlight пропускает клавиши к оверлею (`MoonlightKeysService.bypass`).
    package var isOverlayOpen: Bool { !windows.isEmpty }
    /// Оверлей показан и стал ключевым (приложение пишет в журнал, отпустил ли Moonlight мышь).
    package var onOverlayShown: () -> Void = {}

    private init() {}

    package func sync() {
        let center = HotKeyCenter.shared
        if UserDefaults.standard.bool(forKey: Pref.screenshot) {
            if !center.isRegistered(id: HotKeyID.screenshot) {
                center.register(id: HotKeyID.screenshot, keyCode: kVK_ANSI_X,
                                modifiers: cmdKey | shiftKey) {
                    AppRouter.shared.runHotKey(HotKeyID.screenshot)
                }
            }
            if !center.isRegistered(id: HotKeyID.screenshotOCR) {
                center.register(id: HotKeyID.screenshotOCR, keyCode: kVK_ANSI_X,
                                modifiers: cmdKey | shiftKey | optionKey) {
                    AppRouter.shared.runHotKey(HotKeyID.screenshotOCR)
                }
            }
            isRunning = center.isRegistered(id: HotKeyID.screenshot)
        } else {
            center.unregister(id: HotKeyID.screenshot)
            center.unregister(id: HotKeyID.screenshotOCR)
            isRunning = false
        }
    }

    // MARK: - Захват

    /// false — захват не начался (идёт запись или длинный снимок, нет разрешения, уже открыт).
    @discardableResult
    package func start(_ mode: Mode) -> Bool {
        // ⌘⇧X во время записи экрана — остановить её.
        if let recorder = ScreenRecorder.current {
            recorder.stop()
            return false
        }
        guard admit() else { return false }
        guard mayCapture() else {
            Permissions.requestScreenRecording()
            Toast.show(L("Разрешите Mac Utils «Запись экрана» в настройках конфиденциальности"),
                       symbol: "exclamationmark.triangle.fill", tint: .orange)
            return false
        }
        capturingSince = Date()
        captureGeneration += 1
        let generation = captureGeneration
        // Запоминаем программу до того, как оверлей заберёт фокус.
        ScreenshotLibrary.shared.captureApp = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        // Панель шагов и предпросмотр коллажа прячутся и исключаются из кадра.
        let hidden = StepsSession.prepareForCapture()
        let snapFrames = WindowSnap.visibleWindowFrames()
        Task { @MainActor in
            defer { if self.captureGeneration == generation { self.capturingSince = nil } }
            do {
                // ScreenCaptureKit может не ответить (занят replayd, чужой поток захвата): без предела захват
                // не заканчивался бы, и все следующие ⌘⇧X молча игнорировались.
                let shots = try await TimeLimit.run(seconds: ShotGate.captureTimeout) {
                    try await self.grab(hidden)
                }
                // Захват успели признать зависшим и сбросить: запоздавший кадр не показываем.
                guard self.captureGeneration == generation else { return }
                guard !shots.isEmpty else {
                    StepsSession.captureClosed()
                    return
                }
                self.present(shots: shots, snapFrames: snapFrames, mode: mode)
            } catch is TimeLimitExceeded {
                guard self.captureGeneration == generation else { return }
                Log.capture.error("Снимок: ScreenCaptureKit не ответил за \(ShotGate.captureTimeout, privacy: .public) с — захват отменён")
                StepsSession.captureClosed()
                Toast.show(ShotGate.timeoutMessage, symbol: "exclamationmark.triangle.fill", tint: .orange)
            } catch {
                guard self.captureGeneration == generation else { return }
                StepsSession.captureClosed()
                Toast.show(L("Не удалось сделать снимок: %@", "\(error.localizedDescription)"),
                           symbol: "exclamationmark.triangle.fill", tint: .orange)
            }
        }
        return true
    }

    /// Пускает новый снимок или объясняет, почему нет. Зависшее состояние прошлого снимка сбрасывается.
    private func admit() -> Bool {
        let scroll = ScrollCapture.current.map { ShotGate.Scroll(showing: $0.isShowing, age: $0.age) }
        let decision = ShotGate.decide(capturingFor: capturingSince.map { Date().timeIntervalSince($0) },
                                       overlays: windows.count, visibleOverlays: windows.filter(\.isVisible).count,
                                       scroll: scroll)
        switch decision {
        case .busy(let busy):
            Log.capture.notice("Снимок: ⌘⇧X во время \(String(describing: busy), privacy: .public)")
            if busy == .overlayOpen {
                // Поднять оверлей, не активируя Mac Utils (см. `present`).
                (windows.first { $0.isKeyWindow } ?? windows.first)?.makeKeyAndOrderFrontOnScreen()
            }
            if let message = ShotGate.message(busy) {
                Toast.show(message, symbol: "hourglass", tint: .orange)
            }
            return false
        case .proceed(let reset):
            for stale in reset {
                Log.capture.error("Снимок: сброшено зависшее состояние \(String(describing: stale), privacy: .public)")
                switch stale {
                case .capture:
                    capturingSince = nil
                    captureGeneration += 1
                case .overlays:
                    close()
                case .scroll:
                    ScrollCapture.current?.abandon()
                }
            }
            return true
        }
    }

    private func present(shots: [ScreenShot], snapFrames: [CGRect], mode: Mode) {
        let mouse = NSEvent.mouseLocation
        for shot in shots {
            let window = CaptureWindow.make(shot: shot, snapFrames: snapFrames, mode: mode)
            windows.append(window)
            window.orderFrontRegardlessOnScreen()
        }
        // Без `NSApp.activate`: фоновое приложение, активированное поверх полноэкранной программы (Moonlight), уводит с её
        // Space на рабочий стол — он мелькал на секунду, а при закрытии `FocusReturn` возвращал Space обратно. Оверлей —
        // неактивирующая панель на всех Space и рядом с полноэкранными окнами: ключевой становится без активации,
        // прошлая программа остаётся впереди и получает фокус обратно, когда оверлей закроется.
        if !AppRouter.shared.settingsVisible() { FocusReturn.remember() }
        var keyWindow = windows.first { NSMouseInRect(mouse, $0.frame, false) } ?? windows.first
        // Следующий шаг коллажа: область прошлого шага (или переснимаемого) уже выделена — Enter снимает её.
        if mode == .edit, let proposed = StepsSession.proposedRect,
           let window = windows.first(where: { $0.frame.contains(CGPoint(x: proposed.midX, y: proposed.midY)) }) {
            let local = proposed.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY).intersection(window.captureView.bounds)
            if local.width >= 4, local.height >= 4 {
                window.captureView.preselect(local)
                keyWindow = window
            }
        }
        keyWindow?.makeKeyAndOrderFrontOnScreen()
        NSCursor.crosshair.set()
        startKeyTap()
        onOverlayShown()
    }

    private func startKeyTap() {
        // Под тестами перехват клавиш не ставится (это настоящий перехват событий на Mac).
        guard !AppEnvironment.isRunningTests else { return }
        if keyTap == nil {
            keyTap = EventTap(types: [.keyDown]) { [weak self] _, event in
                self?.routeKey(event) ?? true
            }
        }
        if keyTap?.start() != true {
            Log.capture.error("Не удалось создать перехват клавиш для снимка")
        }
    }

    /// Возвращает `false`, если клавиша обработана оверлеем и её нужно поглотить.
    private func routeKey(_ cgEvent: CGEvent) -> Bool {
        guard let view = activeView, !view.isEditingText,
              let event = NSEvent(cgEvent: cgEvent) else { return true }
        return !view.handleKey(event)
    }

    /// Оверлей, которому адресованы клавиши: ключевой, с выделением или под курсором.
    private var activeView: CaptureView? {
        let mouse = NSEvent.mouseLocation
        return (windows.first { $0.isKeyWindow }
            ?? windows.first { $0.captureView.hasSelection }
            ?? windows.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? windows.first)?.captureView
    }

    /// Перерисовать оверлеи всех экранов (сменился режим выбора окна).
    package func redrawAll() {
        for window in windows { window.captureView.needsDisplay = true }
    }

        /// Новое выделение на одном экране сбрасывает выделение на остальных.
    package func selectionBegan(in view: CaptureView) {
        for window in windows where window.captureView !== view {
            window.captureView.resetSelection()
        }
    }

    /// `resumeSteps` — вернуть панель шагов или предпросмотр коллажа; не нужно, когда захват уступает место
    /// записи экрана или длинному снимку (тогда они вернутся сами, когда те закончатся).
    package func close(resumeSteps: Bool = true) {
        keyTap?.stop()
        for window in windows {
            window.orderOut(nil)
        }
        windows.removeAll()
        NSCursor.arrow.set()
        // Если вернулся предпросмотр коллажа, фокус остаётся у него: иначе он ушёл бы за окно прошлого приложения.
        let previewShown = StepsSession.captureClosed(resume: resumeSteps)
        if previewShown {
            FocusReturn.forget()
        } else if !AppRouter.shared.settingsVisible() {
            // Mac Utils не активировалась (оверлей — неактивирующая панель): прошлая программа и так впереди, её не трогать —
            // повторная активация полноэкранной программы снова гоняла бы Space. Вернуть фокус, только если Mac Utils
            // всё же стала активной (что-то открылось поверх оверлея).
            if NSApplication.shared.isActive { FocusReturn.restore() } else { FocusReturn.forget() }
        }
    }

    // MARK: - Результат

    package func copy(_ image: CGImage) {
        close()
        complete(image, prefix: "Снимок экрана", clipboard: true, folder: false) { _, copied in  // l10n: data — имя файла
            if copied { Toast.show(ScreenshotHooks.copied(image) ?? L("Снимок скопирован"), symbol: "doc.on.clipboard.fill", tint: .accentColor) }
        }
    }

    package func save(_ image: CGImage) {
        close()
        complete(image, prefix: "Снимок экрана", clipboard: false, folder: true) { saved, _ in  // l10n: data — имя файла
            switch saved {
            case .success(let url)?:
                Toast.show(L("Сохранено: %@", "\(url.lastPathComponent)"), symbol: "square.and.arrow.down.fill", tint: .green)
            case .failure(let error)?:
                Toast.show(L("Не удалось сохранить: %@", "\(error.localizedDescription)"),
                           symbol: "exclamationmark.triangle.fill", tint: .orange)
            case nil:
                break
            }
        }
    }

    /// Основное действие (Enter, двойной клик): куда — по настройке «Куда сохранять».
    package func deliver(_ image: CGImage) {
        switch Pref.screenshotDestinationValue {
        case .clipboard:
            copy(image)
        case .folder:
            save(image)
        case .both:
            close()
            deliverBoth(image, prefix: "Снимок экрана", long: false)  // l10n: data — имя файла
        }
    }

    // MARK: - Коллаж шагов

    /// Сохранить коллаж в папку снимков. Захват не закрывается (его нет), тостов нет: результат — в `done`,
    /// и коллаж решает сам — закрыть шаги или оставить их и положить картинку в буфер.
    package func saveCollage(_ image: CGImage, done: @escaping @MainActor (Result<URL, Error>) -> Void) {
        complete(image, prefix: "Коллаж шагов", clipboard: false, folder: true,  // l10n: data — имя файла
                 encodeFailed: { done(.failure(CollageEncodingError())) }) { saved, _ in
            done(saved ?? .failure(CollageEncodingError()))
        }
    }

    /// Скопировать коллаж в буфер обмена. `done(false)` — не получилось (не закодировался, или за это время
    /// в буфер скопировали что-то новее).
    package func copyCollage(_ image: CGImage, done: @escaping @MainActor (Bool) -> Void) {
        complete(image, prefix: "Коллаж шагов", clipboard: true, folder: false,  // l10n: data — имя файла
                 encodeFailed: { done(false) }) { _, copied in done(copied) }
    }

    /// Запись экрана: оверлей закрывается, область снимается видео.
    package func startRecording(rect: NSRect) {
        close(resumeSteps: false)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            ScreenRecorder.start(rect: rect)
        }
    }

    /// Длинный снимок: закрываем оверлей, пользователь прокручивает, мы склеиваем кадры.
    package func startScrollCapture(rect: NSRect) {
        close(resumeSteps: false)
        Task { @MainActor in
            // Даём оверлею исчезнуть, а фокусу вернуться к прокручиваемому окну.
            try? await Task.sleep(nanoseconds: 250_000_000)
            ScrollCapture.start(rect: rect)
        }
    }

    /// Длинный снимок готов: туда же, куда и обычные снимки.
    package func deliverLongImage(_ image: CGImage) {
        let size = "\(image.height) px"
        switch Pref.screenshotDestinationValue {
        case .clipboard:
            complete(image, prefix: "Длинный снимок", clipboard: true, folder: false) { _, copied in  // l10n: data — имя файла
                if copied { Toast.show(L("Длинный снимок скопирован (%@)", "\(size)"), symbol: "scroll.fill", tint: .green) }
            }
        case .folder:
            complete(image, prefix: "Длинный снимок", clipboard: false, folder: true) { saved, _ in  // l10n: data — имя файла
                switch saved {
                case .success?:
                    Toast.show(L("Длинный снимок сохранён (%@)", "\(size)"), symbol: "scroll.fill", tint: .green)
                case .failure(let error)?:
                    Toast.show(L("Не удалось сохранить: %@", "\(error.localizedDescription)"),
                               symbol: "exclamationmark.triangle.fill", tint: .orange)
                case nil:
                    break
                }
            }
        case .both:
            deliverBoth(image, prefix: "Длинный снимок", long: true)  // l10n: data — имя файла
        }
    }

    private func deliverBoth(_ image: CGImage, prefix: String, long: Bool) {
        complete(image, prefix: prefix, clipboard: true, folder: true) { saved, copied in
            switch saved {
            case .success? where copied:
                Toast.show(ScreenshotHooks.copied(image).map { L("%@. Файл сохранён", "\($0)") }
                    ?? (long ? L("Длинный снимок скопирован и сохранён") : L("Снимок скопирован и сохранён")),
                           symbol: "checkmark.circle.fill", tint: .green)
            case .success?:
                // Пока кодировался этот снимок, в буфер скопировали более новый: этот только сохранён.
                Toast.show(long ? L("Длинный снимок сохранён") : L("Снимок сохранён"), symbol: "checkmark.circle.fill", tint: .green)
            case .failure(let error)?:
                Toast.show(L("Скопировано, но не сохранено: %@", "\(error.localizedDescription)"),
                           symbol: "exclamationmark.triangle.fill", tint: .orange)
            case nil:
                break
            }
        }
    }

    /// Общий путь доставки. Кодирование PNG и запись файла идут вне главного потока; в буфер обмена кладётся PNG,
    /// а TIFF кодируется лениво, только если приложение его запросит. Занятое имя файла не перезаписывается.
    /// `done(saved, copied)`: `saved` — результат записи (nil, если в папку не писали); `copied` — снимок лежит в буфере
    /// (false, если за время кодирования пользователь скопировал более новый: в буфере остаётся последний, а не самый медленный).
    /// `encodeFailed` — вместо общего тоста, когда PNG не получился (вызывающий сам решает, что делать).
    private func complete(_ image: CGImage, prefix: String, clipboard: Bool, folder: Bool,
                          encodeFailed: (@MainActor () -> Void)? = nil,
                          done: @escaping @MainActor (Result<URL, Error>?, Bool) -> Void) {
        let library = ScreenshotLibrary.shared
        // Скопированное только в буфер тоже может попасть в умную папку и в «Мои снимки».
        let keepsCopy = clipboard && !folder && library.enabled && UserDefaults.standard.bool(forKey: Pref.screenshotLibraryClipboard)
        var target: (url: URL, app: String)?
        var reserveError: Error?
        if folder || keepsCopy {
            do { target = (try Self.destinationURL(prefix: prefix), library.captureApp) } catch { reserveError = error }
        }
        let boxed = UncheckedSendable(image)
        // Выход или автообновление в эти секунды не должны терять снимок (кодирование длинного — секунды).
        BusyRegistry.shared.begin(.screenshotSaving)
        let ticket = clipboard ? Self.clipboardTickets.next() : 0
        Task { @MainActor in
            defer { BusyRegistry.shared.end(.screenshotSaving) }
            let png = await Task.detached(priority: .userInitiated) { ScreenshotEncoding.png(boxed.value) }.value
            guard let png else {
                if let encodeFailed {
                    encodeFailed()
                } else {
                    Toast.show(L("Не удалось закодировать снимок"), symbol: "exclamationmark.triangle.fill", tint: .orange)
                }
                return
            }
            let copied = clipboard && Self.clipboardTickets.isLatest(ticket)
            if copied { Self.putOnPasteboard(png, boxed.value) }
            guard let target else {
                done(folder ? reserveError.map { .failure($0) } : nil, copied)
                return
            }
            let written = await Task.detached(priority: .userInitiated) {
                Result { try ScreenshotEncoding.write(png, to: target.url) }
            }.value
            if case .success(let url) = written { library.add(url, image: nil, app: target.app) }
            done(folder ? written : nil, copied)
        }
    }

    private static var lazyTIFF: LazyTIFFProvider?
    private static var clipboardTickets = ClipboardTickets()

    private static func putOnPasteboard(_ png: Data, _ image: CGImage) {
        let pasteboard = NSPasteboard.general
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        let provider = LazyTIFFProvider(image)
        lazyTIFF = provider   // провайдер должен жить, пока кто-то может запросить TIFF
        provider.onFinish = { [weak provider] in
            // Буфер занят другим содержимым: кадр (десятки МБ для 5K) больше не нужен.
            DispatchQueue.main.async { MainActor.assumeIsolated { if lazyTIFF === provider { lazyTIFF = nil } } }
        }
        item.setDataProvider(provider, forTypes: [.tiff])
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    /// Путь для нового снимка (умная папка: день и программа). Имя с точностью до секунды, уникальность — при записи.
    private static func destinationURL(prefix: String) throws -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'в' HH.mm.ss"  // l10n: data — имя файла
        let folder = Pref.screenshotDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return ScreenshotLibrary.shared.destination(fileName: "\(prefix) \(formatter.string(from: Date())).png", root: folder)
    }

    package func recognizeText(_ image: CGImage) {
        close()
        Task.detached(priority: .userInitiated) {
            let text = TextRecognizer.recognize(image)
            await MainActor.run {
                if text.isEmpty {
                    Toast.show(L("Текст не найден"), symbol: "text.viewfinder", tint: .orange)
                } else {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(text, forType: .string)
                    Toast.show(L("Текст скопирован"), symbol: "text.viewfinder", tint: .green)
                }
            }
        }
    }
}

// MARK: - Снимок экранов

package struct CollageEncodingError: LocalizedError {
    package var errorDescription: String? { L("не удалось закодировать картинку") }
}

/// Рамки видимых окон (в координатах Cocoa) для «прилипания» выделения к окну.
@MainActor
package enum WindowSnap {
    package static func visibleWindowFrames() -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { info -> CGRect? in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != ownPID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width > 40, bounds.height > 40 else { return nil }
            // CG: начало координат сверху слева основного экрана; Cocoa — снизу слева.
            return CGRect(x: bounds.minX, y: primaryHeight - bounds.maxY,
                          width: bounds.width, height: bounds.height)
        }
    }
}

// MARK: - OCR
