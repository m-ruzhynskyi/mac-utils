import AppKit
import Carbon.HIToolbox
import MUCore
import MUTheme
import MULink
import MUDesign
import MUCutPaste
import MUWinKeys
import MUCopilot
import MUFocus
import MUSmoothScroll
import MUAppSwitcher
import MUWellbeing
import MUAppInputSource
import MUMeetings
import MUQR
import MUUpdate
import MUAudio
import MULayoutFix
import MUAppVolume
import MUWindowSnap
import MUAI
import MUDownloadsSorter
import MUDropShelf
import MUCheatSheet
import MUAnnotate
import MUScreenShare
import MUScreenshot
import MUVideoPlayer
import MUTextEditor
import MUHiddenScreen
import MUMoonlightKeys
import MUPCClipboard
import MUGaze

/// Приложение живёт без иконки в Dock и в строке меню (LSUIElement).
/// Окно настроек открывается при повторном запуске приложения
/// (двойной клик в Finder / Launchpad / Spotlight) и по ⌃⌥⌘ ,
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var trustTimer: Timer?
    private var lastTrusted = false
    private var syncScheduled = false
    /// «Скрытый экран» в отладочном запуске (`--hidden-screen-debug`), без интерфейса.
    private var hiddenScreenDebug: HiddenScreenDebugSession?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Шрифты интерфейса (Graphite) — до первого окна; не вышло — системный шрифт.
        DSFonts.registerAll()
        Pref.register()
        // Тема интерфейса (светлая/тёмная/как в системе) — до первого окна, чтобы оно не мигнуло другой темой.
        ThemeController.applyStored()
        // Язык интерфейса — до первого окна и до `seedChangelog` (чистая установка не должна выглядеть обновлением).
        LanguageGlue.start()
        // Каталог «Функции»: свои умолчания, перенос настроек при обновлении, сочетания выключенных функций не регистрируются.
        FeatureGlue.prepare()
        SettingsSection.installAppSubtitles()
        // Обновившийся, который ещё не выбирал язык, сначала видит окно выбора (один раз), «Что нового» — после него.
        AppRouter.shared.showWhatsNewIfUpdated = { LanguageGlue.beforeWhatsNew { WhatsNewWindowController.shared.showIfUpdated() } }
        AppRouter.shared.prepareForRelaunch = { AppSwitcher.shared.shutdown() }
        AppRouter.shared.settingsVisible = { SettingsWindowController.shared.isVisible }
        AppRouter.shared.syncDock = { AppDelegate.syncDock(editorOpen: $0, playerOpen: $1) }
        AppRouter.shared.openMedia = { PlayerWindowController.open($0) }
        AppRouter.shared.playerIsKey = { PlayerWindowController.isKey }
        AppRouter.shared.openPlayerPanel = { PlayerWindowController.openPanel() }
        AppRouter.shared.showShotsLibrary = { ToolsWindowController.shared.show(.shots) }
        AppRouter.shared.addShot = { ScreenshotLibrary.shared.add($0, image: $1, app: $2) }
        AppRouter.shared.refreshRecordingFilter = { ScreenRecorder.current?.refreshFilter() }
        AppRouter.shared.drawOnScreen = { ScreenAnnotator.shared.startForShare(on: $0) }
        AppRouter.shared.stopDrawing = { ScreenAnnotator.shared.stopForShare() }
        AppRouter.shared.drawingWindowNumber = { ScreenAnnotator.shared.toolbarWindowNumber }
        AppRouter.shared.drawingChanged = { ShareBar.shared.drawingChanged($0) }
        AppRouter.shared.hideFromViewers = { ScreenShare.shared.hideFromViewers(then: $0) }
        AppRouter.shared.cheatFrontGroups = { PlayerWindowController.isKey ? [PlayerShortcuts.cheatGroup] : [] }
        AppRouter.shared.cheatMacUtilsGroup = { MainActor.assumeIsolated { CheatSheetGroups.macUtilsGroup() } }
        AppRouter.shared.isInApplications = { MoveToApplications.isInApplications }
        AppRouter.shared.runHotKey = { id in HotKeyAction.action(forHotKeyID: id).map { AppAction(hotKey: $0).run() } }
        KeepAwake.shared.observeWake()
        BusyRegistry.shared.installDefaultProviders()
        observeSystemShutdown()
        FinderOpener.watchFront()
        PanelTabs.migrate()
        hiddenScreenDebug = HiddenScreenDebugSession.startIfRequested()
        // Клавиатура Mac в Moonlight (MOON-2). Все горячие клавиши Mac Utils (снимок экрана, настройки и другие) — текущие
        // значения из настроек: в Moonlight они не заменяются и не уходят на ПК. Снимок поверх Moonlight — подпись тоста про ПК.
        let reserved: () -> [MoonlightReservedKey] = { MoonlightKeysGlue.reservedKeys() }
        MoonlightKeysService.shared.reservedKeys = reserved
        MoonlightKeysService.shared.runHotKey = { id in AppRouter.shared.runHotKey(id) }
        // ⌘Tab при Moonlight впереди: системный переключатель выключен (захват системных сочетаний) — свой, с ⌘.
        MoonlightKeysService.shared.runMac = { MoonlightKeysGlue.runMac($0) }
        // Пока открыт переключатель или оверлей снимка (он не активирует Mac Utils — Moonlight остаётся впереди), клавиши
        // идут к ним, а не в стрим.
        MoonlightKeysService.shared.bypass = { MoonlightKeysGlue.bypass() }
        // Клавиатура Mac в Windows App (этап ④): пока открыт переключатель или оверлей снимка — без замен.
        WindowsAppKeysService.shared.bypass = { MoonlightKeysGlue.bypass() }
        ScreenshotService.shared.onOverlayShown = { MoonlightKeysGlue.overlayShown() }
        // ⌥Tab при стриме впереди (Moonlight, MU Stream) — Alt+Tab на ПК, переключатель Mac Utils его не берёт (и без исключения).
        AppSwitcher.shared.frontKeepsTab = { MoonlightKeysGlue.frontKeepsTab(command: $0) }
        MoonlightReturn.shared.start()
        MoonlightScreenshot.sink = LinkPCClipboard.shared
        ScreenshotHooks.copied = { image in
            // Снимок поверх Moonlight уходит на ПК своим путём (§6.2) — общий буфер это изменение не повторяет.
            if MoonlightKeysService.shared.moonlightWasFront { PCClipboardService.shared.skipCurrentChange() }
            return MoonlightScreenshot.delivered(image, moonlightWasFront: MoonlightKeysService.shared.moonlightWasFront)
        }
        // Прототип: только ключом запуска `--moonlight-keys-probe` (пока он идёт, сервис выключен).
        MoonlightKeysProbe.reservedKeys = reserved
        MoonlightKeysProbe.runHotKey = { id in AppRouter.shared.runHotKey(id) }
        MoonlightKeysProbe.runMac = { MoonlightKeysGlue.runMac($0) }
        MoonlightKeysProbe.bypass = { MoonlightKeysGlue.bypass() }
        if MoonlightKeysProbe.startIfRequested() != nil {
            let run = AppRouter.shared.runHotKey
            AppRouter.shared.runHotKey = { id in
                MoonlightKeysProbe.current?.noteHotKey(id)
                run(id)
            }
        }
        HotKeyCenter.shared.resolver = { HotKeyRegistry.resolve(id: $0, requested: $1) }
        RemoteConnectionsCenter.addPanelTabOnce()
        MainMenu.install()
        lastTrusted = Permissions.accessibility
        // «Взгляд в камеру»: окно отладки — только ключом запуска (`open -n … --args --gaze-debug`).
        if CommandLine.arguments.contains(GazeDebugWindowController.launchArgument) {
            DispatchQueue.main.async { GazeDebugWindowController.shared.show() }
        }
        // Подсказчик: самопроверка — только ключом запуска (`open -n … --args --copilot-selftest`), после запуска остального.
        if let selfTest = CopilotSelfTest.options(CommandLine.arguments) {
            DispatchQueue.main.async { Task { @MainActor in await CopilotSelfTest.run(selfTest) } }
        }
        // MU Link: связь с ПК держится, только если ПК уже связан. Самопроверка (`--mu-link-selftest`) — без настоящей сети.
        // Связь с ПК и всё, что на ней, — только если функция «Windows-ПК» включена (каталог «Функции»).
        if CommandLine.arguments.contains(LinkSelfTest.flag) { LinkCenter.runSelfTestIfRequested() } else { FeatureGlue.startPCIfEnabled() }
        // ПК в строке меню (MOON-3). Самопроверка `--pc-status-selftest` — в main.swift, до запуска приложения.
        // ДБЖ ПК (MOON-7): уведомления и окно «Пропал свет» — по `status` связанного ПК.

        NotificationCenter.default.addObserver(
            self, selector: #selector(defaultsChanged),
            name: UserDefaults.didChangeNotification, object: nil)

        HotKeyCenter.shared.register(
            id: HotKeyID.settings,
            keyCode: kVK_ANSI_Comma,
            modifiers: cmdKey | optionKey | controlKey
        ) {
            AppAction(hotKey: .settings).run()
        }
        HotKeyCenter.shared.register(
            id: HotKeyID.tools,
            keyCode: kVK_ANSI_T,
            modifiers: cmdKey | optionKey | controlKey
        ) {
            AppAction(hotKey: .tools).run()
        }
        syncFeatureSearchHotKey()
        HotKeyCenter.shared.register(
            id: HotKeyID.textEditor,
            keyCode: kVK_ANSI_E,
            modifiers: cmdKey | optionKey | controlKey
        ) {
            AppAction(hotKey: .textEditor).run()
        }
        HotKeyCenter.shared.register(
            id: HotKeyID.videoPlayer,
            keyCode: kVK_ANSI_P,
            modifiers: cmdKey | optionKey | controlKey
        ) {
            AppAction(hotKey: .videoPlayer).run()
        }

        // Чистая установка: «Что нового» не нужно (оно только после обновления). Делаем до `Updater.start()`.
        let launchDefaults = UserDefaults.standard
        let firstLaunch = !launchDefaults.bool(forKey: Pref.didShowWelcome)
        FirstRun.beginOnboardingIfFirstLaunch(defaults: launchDefaults, firstLaunch: firstLaunch)
        FirstRun.seedChangelog(defaults: launchDefaults, current: Changelog.family(Updater.shared.currentVersion), welcomeShown: !firstLaunch)
        let plan = FirstRun.plan(firstLaunch: firstLaunch, accessibility: Permissions.accessibility,
                                 needsAccessibility: FeatureGlue.catalog.enabledPermissions.contains(.accessibility),
                                 wantsMoveOffer: MoveToApplications.wantsOffer)
        syncFeatures()
        if plan.offerMove { DispatchQueue.main.async { MoveToApplications.offerIfNeeded() } }
        // Модель не грузим заранее: она держит ~5 ГБ памяти; загрузится при первом запросе.
        Updater.shared.start()
        // Спрашиваем не посреди запуска (там и так «Перенести?»/разрешения), а чуть позже.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { MainActor.assumeIsolated { ToolsLauncher.start() } }

        // Выдали или отозвали «Универсальный доступ» — утилиты включаются и выключаются сами. Система сообщает об этом
        // уведомлением; опрос — запасной: раз в 2 с, пока доступа нет, и раз в 5 с, когда он есть (отзыв доступа
        // при живом перехвате клавиш не должен затягиваться).
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.accessibility.api"),
                                                            object: nil, queue: .main) { _ in
            // Список доверенных программ система обновляет чуть позже уведомления.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.checkTrust() }
            }
        }
        scheduleTrustCheck()

        if plan.showSettings {
            launchDefaults.set(true, forKey: Pref.didShowWelcome)
            SettingsWindowController.shared.show()
        }
    }

    /// Ссылки `macutils://…` — те же действия, что горячие клавиши, панель и «Команды» (`AppAction`, список — страница
    /// «Команды и ссылки»). Файлы («Открыть с помощью», перетаскивание на значок в Dock): видео и звук — в плеер,
    /// субтитры — к видео в открытом плеере, остальное — вкладками текстового редактора.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        let route = FileRoute.split(files, playerOpen: PlayerWindowController.anyOpen)
        // Открыть файл — явная просьба человека: выключенный плеер или редактор включается сам, с плашкой.
        FeatureGlue.enableForOpenedFiles(player: !route.player.isEmpty, editor: !route.editor.isEmpty)
        if !route.player.isEmpty { PlayerWindowController.open(route.player) }
        if !route.editor.isEmpty { EditorWindowController.shared.open(route.editor) }
        for url in urls where url.scheme == "macutils" {
            if let action = AppAction(url: url) {
                action.runFromLink()
                continue
            }
            switch url.host {
            #if DEBUG
            // Только для проверок: оборвать связь трансляции, как при сбое сети. В рабочей сборке такой ссылки нет.
            case "share-drop": ScreenShare.shared.simulateDrop()
            #endif
            case "meeting-report":
                if let name = url.query?.removingPercentEncoding, let folder = MeetingRecorder.folder(named: name, root: MeetingRecorder.root) {
                    Task { await MeetingRecorder.shared.process(.init(folder: folder), reportOnly: true) }
                }
            case "meeting-process":
                // macutils://meeting-process?2026-10-07%2020.30 — заново расшифровать встречу из папки «Встречи».
                if let name = url.query?.removingPercentEncoding, let folder = MeetingRecorder.folder(named: name, root: MeetingRecorder.root) {
                    Task { await MeetingRecorder.shared.process(.init(folder: folder)) }
                }
            default: SettingsWindowController.shared.show()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Клик по значку в Dock во время просмотра — к окну трансляции.
        if ShareViewer.shared.isWindowOpen {
            ShareViewer.shared.showWindow()
            return false
        }
        // Значок в Dock появился из-за плеера или редактора — к ним (последний активный).
        if PlayerWindowController.anyOpen, !EditorWindowController.shared.isKey {
            PlayerWindowController.show()
            return false
        }
        if EditorWindowController.shared.isOpen {
            EditorWindowController.shared.show()
            return false
        }
        SettingsWindowController.shared.show()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Выключение, перезагрузка или выход из системы уже запрошены: окон не показываем, человека может не быть рядом.
    private var shutdownFlag = SystemShutdownFlag()
    private var systemIsShuttingDown: Bool { shutdownFlag.isActive() }
    private var terminationReplied = false

    private func observeSystemShutdown() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdownFlag.note() }
        }
    }

    /// Выход (⌘Q, «Выйти») во время записи, эфира и т. п.: спросить, остановить штатно и только потом выйти.
    /// При системном завершении (и после подтверждения перезапуска ради обновления) — без вопроса, с коротким пределом ожидания.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Редактор: черновики и сессия записываются сразу; без автосохранения — вопрос о несохранённом.
        guard EditorWindowController.shared.prepareForTermination() else { return .terminateCancel }
        let reasons = BusyRegistry.shared.active
        // Две независимые проверки: уведомление о выключении (за последние две минуты) и причина в самом событии выхода.
        let quitCode = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue
        let systemQuit = systemIsShuttingDown || QuitReason.isSystemShutdown(quitCode)
        if systemQuit { shutdownFlag.note() }
        let plan = BusyRegistry.terminationPlan(reasons: reasons, systemShutdown: systemQuit,
                                                confirmed: BusyRegistry.shared.terminationConfirmed)
        let silent: Bool
        switch plan {
        case .now:
            return .terminateNow
        case .windDownSilently:
            silent = true
        case .ask(let prompt):
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = prompt.title
            alert.informativeText = prompt.message
            alert.addButton(withTitle: prompt.confirm)
            alert.addButton(withTitle: prompt.cancel)
            ScreenOutput.activateApp(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
            silent = false
        }
        terminationReplied = false
        windDownStarted = false
        terminationGeneration += 1
        let generation = terminationGeneration
        let order = BusyRegistry.windDownOrder(reasons)
        Task { @MainActor in
            self.windDownStarted = true
            await Self.windDown(order, silent: silent)
            self.replyTermination()
        }
        if systemQuit {
            // Система не ждёт: после короткого предела выходим в любом случае.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(BusyRegistry.systemShutdownLimit * 1_000_000_000))
                self.replyTermination()
            }
        }
        // Страховка на таймерах цикла событий (они срабатывают и во вложенном цикле `.terminateLater`, даже когда
        // главная очередь стоит): задача завершения не началась — останавливаем всё сразу; не уложилась — выходим.
        armTerminationTimer(after: BusyRegistry.windDownStartGrace) { [weak self] in
            guard let self, self.terminationGeneration == generation,
                  !self.terminationReplied, !self.windDownStarted else { return }
            Log.capture.error("Выход: задача завершения не запустилась за \(BusyRegistry.windDownStartGrace, privacy: .public) с — останавливаю сразу")
            for reason in order { _ = Self.beginStop(reason) }
            self.replyTermination()
        }
        armTerminationTimer(after: BusyRegistry.windDownLimit(order, silent: silent)) { [weak self] in
            guard let self, self.terminationGeneration == generation, !self.terminationReplied else { return }
            Log.capture.error("Выход: штатное завершение не уложилось в предел — выхожу")
            self.replyTermination()
        }
        return .terminateLater
    }

    private var windDownStarted = false
    /// Номер запроса выхода: таймеры прошлого (отменённого) запроса не отвечают за новый.
    private var terminationGeneration = 0

    private func replyTermination() {
        guard !terminationReplied else { return }
        terminationReplied = true
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    private func armTerminationTimer(after seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Начать штатную остановку причины (синхронно). false — останавливать нечего и ждать не нужно.
    private static func beginStop(_ reason: BusyRegistry.Reason) -> Bool {
        switch reason {
        case .screenRecording:
            ScreenRecorder.current?.stop()
        case .meetingRecording:
            MeetingRecorder.shared.stop()
        case .scrollCapture:
            ScrollCapture.current?.finish()
        case .steps:
            StepsSession.current?.finish()
        case .broadcast:
            ScreenShare.shared.stop()
        case .viewing:
            ShareViewer.shared.stopWatching()
        case .screenshotSaving:
            break   // останавливать нечего: ждём, пока снимок закодируется и запишется
        case .meetingProcessing, .uninstalling:
            return false
        }
        return true
    }

    /// Штатно завершает идущее: запись сохраняется, эфир закрывается. Ждёт ограниченное время на каждое.
    private static func windDown(_ reasons: [BusyRegistry.Reason], silent: Bool) async {
        let registry = BusyRegistry.shared
        for reason in reasons {
            guard beginStop(reason) else { continue }
            // Запись дописывается в файл (GIF собирается долго): даём закончиться, но в рамках предела.
            for _ in 0..<BusyRegistry.waitAttempts(for: reason, silent: silent) where registry.isActive(reason) {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            // Запись встречи сразу уходит в «обработку», а файл закрывается чуть позже: ждём закрытия, но не расшифровку.
            if reason == .meetingRecording { try? await Task.sleep(nanoseconds: 2_500_000_000) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Плеер: место запоминается и при выходе с открытым окном.
        for controller in PlayerWindowController.windows { controller.model.savePosition() }
        CopilotGlue.shared.shutdown()
        // До «Скрытого экрана»: пока он включён, известно, какие окна показывать нельзя.
        WindowParking.shared.shutdown()
        HiddenScreenEngine.shared.shutdown()
        WinterGlue.shared.shutdown()
        DockGlue.shared.shutdown()
        WarmScreen.shared.shutdown()
        KeepAwake.shared.shutdown()
        AppSwitcher.shared.shutdown()
        // Сначала спрятать Claude/ChatGPT, потом снять скрытый дисплей — иначе их окна выпадут на основной экран.
        hiddenScreenDebug?.stop()
        // Камера закрывается, сервер Syphon уходит из списка OBS.
        GazeService.shared.shutdown()
        LinkCenter.stop()
        PCStatusCenter.stop()
        PCDesktopCenter.stop()
        PCFilesCenter.stop()
    }

    @objc private func defaultsChanged() {
        guard !syncScheduled else { return }
        syncScheduled = true
        DispatchQueue.main.async {
            self.syncScheduled = false
            self.syncFeatures()
        }
    }

    @objc private func checkTrust() {
        let trusted = Permissions.accessibility
        guard trusted != lastTrusted else { return }
        lastTrusted = trusted
        syncFeatures()
        scheduleTrustCheck()
    }

    /// Запасной опрос доступа: чаще, пока его ждём, реже — когда он есть.
    private func scheduleTrustCheck() {
        trustTimer?.invalidate()
        let interval = AppDelegate.trustCheckInterval(trusted: lastTrusted)
        let timer = Timer(timeInterval: interval, target: self, selector: #selector(checkTrust), userInfo: nil, repeats: true)
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        trustTimer = timer
    }

    static func trustCheckInterval(trusted: Bool) -> TimeInterval { trusted ? 5 : 2 }

    /// ⌃⌥⌘K — «Поиск функций», если это сочетание не отдано другому действию Mac Utils (`featureSearchOwner`).
    private func syncFeatureSearchHotKey() {
        if HotKeyRegistry.featureSearchOwner() != nil {
            HotKeyCenter.shared.unregister(id: HotKeyID.featureSearch)
            return
        }
        HotKeyCenter.shared.register(id: HotKeyID.featureSearch, keyCode: kVK_ANSI_K, modifiers: cmdKey | optionKey | controlKey) {
            AppAction(hotKey: .featureSearch).run()
        }
    }

    private func syncFeatures() {
        syncFeatureSearchHotKey()
        FinderOpener.syncHotKey()
        FinderCutPaste.shared.sync()
        WinKeys.shared.sync()
        MoonlightKeysService.shared.sync()
        WindowsAppKeysService.shared.sync()
        // Ссылки на ПК: выключатель сразу освобождает или занимает сочетание (ревью #238, п. 3).
        PCLinksGlue.syncHotKey()
        CopilotGlue.shared.registerHotKeys()
        HiddenScreenUI.controller = HiddenScreenEngine.shared
        HiddenScreenGlue.shared.sync()
        ShareStartNotice.shared.sync(enabled: FeatureGlue.isOn("share"))
        WinterGlue.shared.sync()
        DockGlue.shared.sync()
        SmoothScroll.shared.sync()
        AppSwitcher.shared.sync()
        ScreenshotService.shared.sync()
        LayoutFix.shared.sync()
        WindowTiler.shared.sync()
        AppVolume.shared.sync()
        DropShelf.shared.sync()
        CheatSheet.shared.sync()
        DownloadsSorter.shared.sync()
        ScreenshotLibrary.shared.sync()
        QRCodeService.shared.sync()
        AppInputSource.shared.sync()
        BreakReminder.shared.sync()
        WarmScreen.shared.sync()
        ScreenAnnotator.shared.sync()
        WindowPin.shared.sync()
        WindowMemory.shared.sync()
        TextFixer.shared.sync()
        MeetingRecorder.shared.sync()
        FocusBlur.shared.sync()
        AppStatusItem.shared.sync()
        RemoteConnectionsCenter.syncHotKey()
        AdminOffer.shared.sync()
        syncDock()
    }

    /// В Dock — обычное приложение (клик по значку открывает настройки), иначе — фоновое.
    private func syncDock() { Self.syncDock() }

    /// В Dock — если так выбрано в настройках, открыт просмотр трансляции (чтобы окно было легко найти), окно
    /// текстового редактора (у него строка меню «Файл / Правка / … / Кодировка») или окно плеера (полный экран,
    /// PiP и ⌘Tab работают только у обычного приложения). `editorOpen`, `playerOpen` — пока окно открывается или закрывается.
    static func syncDock(editorOpen: Bool? = nil, playerOpen: Bool? = nil) {
        let visible = UserDefaults.standard.bool(forKey: Pref.showInDock) || ShareViewer.shared.isWindowOpen
            || (editorOpen ?? EditorWindowController.shared.isOpen) || (playerOpen ?? PlayerWindowController.anyOpen)
        let policy: NSApplication.ActivationPolicy = visible ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Со значком в Dock Mac Utils есть в своём переключателе, без значка — нет. Системный ⌘Tab эта смена не трогает.
        AppSwitcher.shared.activationPolicyChanged()
        // Окно настроек не должно пропадать при смене режима.
        if policy == .accessory, SettingsWindowController.shared.isVisible {
            DispatchQueue.main.async { SettingsWindowController.shared.show() }
        }
    }
}

/// Куда открыть файлы из Finder и Dock: видео и звук — в плеер; субтитры — в плеер, если он открыт (к текущему видео),
/// иначе в редактор как текст; остальное — в редактор.
enum FileRoute {
    static func split(_ urls: [URL], playerOpen: Bool) -> (player: [URL], editor: [URL]) {
        var player: [URL] = [], editor: [URL] = []
        for url in urls {
            if PlayerMedia.isMedia(url) || (playerOpen && PlayerMedia.isSubtitle(url)) { player.append(url) } else { editor.append(url) }
        }
        return (player, editor)
    }
}
