import AppKit
import Combine
import Carbon.HIToolbox
import MUCore
import MUDesign
import MUAppSwitcher
import MULink
import MUMoonlightKeys
import MUMoonlightStream
import MUPCDesktop
import MUPCRemote
import MUPCStatus

/// «Рабочий стол ПК» (MOON-6) в приложении: сессия `MUPCDesktop` поверх статуса ПК, горячая клавиша, плашка стрима,
/// «Отключиться» — блокировка через MU Link (`lock` → `ack` за 3 с), запасной путь — Win+L в стрим (MOON-2, `MUMoonlightKeys`).
@MainActor
enum PCDesktopCenter {
    static let moonlight = MoonlightApp()
    static let session = DesktopSession(monitor: PCStatusCenter.monitor, moonlight: moonlight,
                                        screens: { DesktopScreen.current() }, cursor: { NSEvent.mouseLocation },
                                        log: { Log.pcStatus.info("\($0, privacy: .private)") })
    private static let locker = LinkLocker()
    private static let winL = MoonlightWinLSender()
    /// Встроенный стрим: MU Stream (GPL-3.0) отдельным процессом из Contents/Helpers, только JSON через stdin/stdout.
    static let component = StreamComponent(log: { Log.pcStatus.info("\($0, privacy: .public)") })
    private static let builtin = BuiltinStream(component: component)
    private static let overlay = StreamOverlay(monitor: PCStatusCenter.monitor, session: session, moonlight: moonlight)
    private static var observers: [NSObjectProtocol] = []
    private static var started = false
    private static var cancellables: Set<AnyCancellable> = []
    private static var hotKeyRegistered = false

    /// Сочетание «Рабочего стола ПК» сейчас (по умолчанию ⌃⌥⌘W, меняется в «Сочетаниях клавиш»).
    static var hotKeyTitle: String { HotKeyRegistry.combo(for: .pcDesktop).title }

    static func start() {
        guard !started else { return }
        started = true
        // Пресеты вкладки «ПК» — пресеты рабочего стола (разрешения ПК, по монитору).
        PCStatusCenter.monitor.presetSource = { session.resolvedPresets() }
        session.locker = locker
        session.keySender = winL
        session.builtin = builtin
        component.onEvent = { event in
            BuiltinEvents.handle(event, disconnect: { disconnect() }, ended: { session.builtinEnded() },
                                 notify: { Toast.show($0, symbol: "exclamationmark.triangle.fill", tint: .orange, duration: 8) })
        }
        session.notify = { title, detail in
            Toast.show(title, symbol: "exclamationmark.triangle.fill", tint: .orange, detail: detail, duration: 8)
        }
        // Moonlight открыт не Mac Utils, а нажали кнопку или чип — спросить в окне Mac Utils, а не закрывать молча.
        session.ask = { q in
            Toast.show(q.title, symbol: "play.display", tint: .accentColor, action: Toast.Action(title: L("Переподключить")) { q.reconnect() },
                       detail: q.detail, secondary: Toast.Action(title: L("Только показать")) { q.showOnly() }, duration: 15)
        }
        overlay.onDisconnect = { disconnect() }
        // Пункт «<имя ПК>» в ⌥Tab — рядом с программами Mac, даже когда стрим не запущен.
        AppSwitcher.shared.extraItems = { switcherItems() }
        // Стрим другого ПК (из его строки): точка на плашке и «пропал» — по строке этого ПК (MU Link и порт RDP).
        PCRemoteCenter.model.$pcs
            .receive(on: RunLoop.main)
            .sink { pcs in MainActor.assumeIsolated { noteRows(pcs) } }
            .store(in: &cancellables)
        // ПК стрима сменился — точка сразу по его строке, не ждать следующего `status` (после присвоения: `receive(on:)`).
        session.$activeTarget
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { _ in MainActor.assumeIsolated { noteRows(PCRemoteCenter.model.pcs) } }
            .store(in: &cancellables)
        // Сочетание — только пока адрес ПК известен: у кого ПК нет, оно не занято во всей системе.
        PCStatusCenter.monitor.$target
            .map { $0 != nil }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { known in MainActor.assumeIsolated { syncHotKey(known) } }
            .store(in: &cancellables)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == MoonlightApp.bundleID else { return }
                MainActor.assumeIsolated { syncOverlay(); session.moonlightClosed() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { session.screensChanged() } }
            }
        })
        syncOverlay()
    }

    static func stop() {
        overlay.stop()
        cancellables.removeAll()
        syncHotKey(false)
        AppSwitcher.shared.extraItems = nil
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o); NotificationCenter.default.removeObserver(o) }
        observers = []
        started = false
    }

    private static func syncHotKey(_ known: Bool) {
        guard known != hotKeyRegistered else { return }
        hotKeyRegistered = known
        if known {
            HotKeyCenter.shared.register(id: HotKeyID.pcDesktop, keyCode: kVK_ANSI_W, modifiers: cmdKey | optionKey | controlKey) {
                MainActor.assumeIsolated { AppAction(hotKey: .pcDesktop).run() }
            }
        } else {
            HotKeyCenter.shared.unregister(id: HotKeyID.pcDesktop)
        }
    }

    /// Строки вкладки «ПК» → сессии: на связи ли ПК стрима, если он не основной, и сколько уже молчит.
    static func noteRows(_ pcs: [PCRemoteInfo]) {
        guard let active = session.activeTarget, !session.activeIsMain,
              let id = PCPanelRules.rosterPC(pcs, host: active.host, aliases: PCStatusCenter.monitor.aliases(of: active.host)),
              let pc = pcs.first(where: { $0.id == id }) else { return }
        session.noteOtherPC(host: active.host, reachable: pc.isReachable, offlineSince: PCPanelRules.offlineSince(pc))
    }

    /// Плашка следит за курсором, только пока Moonlight открыт.
    private static func syncOverlay() {
        moonlight.isRunning ? overlay.start() : overlay.stop()
    }

    /// Карточка «<имя ПК>» для ⌥Tab: только если пункт включён, адрес ПК известен, а Moonlight не открыт
    /// (открытый стрим в ⌥Tab и так есть своим окном).
    static func switcherItems(defaults: UserDefaults = .standard, moonlightRunning: Bool? = nil) -> [SwitcherItem] {
        guard PCDesktopPrefs.bool(PCDesktopPrefs.switcherItem, in: defaults), let target = PCStatusCenter.monitor.target,
              !(moonlightRunning ?? (moonlight.isRunning || component.state.isActive)) else { return [] }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: MoonlightApp.bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSImage(systemSymbolName: "pc", accessibilityDescription: L("ПК")) ?? NSImage()
        return [.action(id: "pc-desktop", title: target.name, appName: L("Рабочий стол ПК"), icon: icon) { open() }]
    }

    /// ⌃⌥⌘W: стрим впереди — спрятать его и вернуть прошлую программу Mac (запасной выход, тест 321925a);
    /// спрятан этим же сочетанием — снова стрим; иначе — открыть «Рабочий стол ПК».
    static func hotKey() {
        if MoonlightReturn.shared.escape() { return }
        open()
    }

    /// Кнопка «Рабочий стол ПК» во вкладке «ПК», пункт в ⌥Tab, ⌃⌥⌘W (без стрима).
    static func open(_ preset: MoonlightPreset? = nil) {
        session.open(preset)
    }

    /// «Рабочий стол» в строке другого ПК во вкладке «ПК»: его адрес, тем, что выбрано в «Чем открывать».
    static func open(_ preset: MoonlightPreset, pc: PCTarget) {
        session.open(preset, pc: pc)
    }

    static func disconnect() {
        Task { @MainActor in await session.disconnect() }
    }

    /// ПК пропал — зависший стрим закрыть (настройка «Закрывать зависший стрим»).
    static func pcGone() { session.pcGone() }

    /// Действия вкладки «ПК» и настроек: главная кнопка — «Рабочий стол ПК» с сочетанием, «Пресеты…» — лист рабочего стола.
    static func statusActions(openSettings: @escaping () -> Void) -> PCStatusActions {
        PCStatusActions(connect: { open($0) }, openSettings: openSettings, connectTitle: L("Рабочий стол ПК"), connectKey: hotKeyTitle,
                        openPresets: { session.settingsShown = true }, connectPC: { open($1, pc: $0) })
    }

    /// `--pc-desktop-selftest`: команды пресетов, выбранный монитор, разбор примера `vdd_settings.xml` — печать и выход.
    /// Ничего не запускается. Вызывается из `main.swift` до запуска приложения.
    static func runSelfTestAndExitIfRequested() {
        guard CommandLine.arguments.contains(PCDesktopSelfTest.flag) else { return }
        PCStatusCenter.monitor.presetSource = { session.resolvedPresets() }
        let lines = PCDesktopSelfTest.run(session: session, monitor: PCStatusCenter.monitor, screens: DesktopScreen.current(),
                                          log: { Log.pcStatus.info("\($0, privacy: .private)") })
        for line in lines { print(line) }
        fflush(stdout)
        exit(0)
    }
}

/// События MU Stream текущего сеанса (запоздавшие события прежнего `StreamComponent` уже отбросил):
/// «Отключиться» в её окне — как в Mac Utils (сначала блокировка Windows); конец сеанса; пояснения — тостом.
enum BuiltinEvents {
    @MainActor
    static func handle(_ event: StreamWire.Event, disconnect: () -> Void, ended: () -> Void, notify: (String) -> Void,
                       keepScale: (Bool) -> Void = { UserDefaults.standard.set($0, forKey: PCDesktopPrefs.keepScale) }) {
        switch event {
        case .disconnectRequested: disconnect()
        case let .notice(text): notify(text)
        // Переключили в меню MU Stream: запомнить, иначе следующее подключение вернуло бы старое.
        case let .keepScale(on): keepScale(on)
        case let .state(.ended(reason, _)) where reason == StreamComponent.noAnswer:
            ended()
            notify(L("MU Stream не ответила, и сеанс не начался. Попробуйте ещё раз"))
        case .closed, .state(.ended): ended()
        // Файлы в окне (pc-files §6) идут в `StreamComponent.onFiles`, сюда не попадают.
        case .hello, .state, .stats, .filesDrag, .filesDropped, .filesCancel: break
        }
    }
}

/// `BuiltinStreaming` для «Рабочего стола ПК» поверх процесса MU Stream: пресет → параметры команды `connect`.
@MainActor
final class BuiltinStream: BuiltinStreaming {
    private let component: StreamComponent
    init(component: StreamComponent) { self.component = component }

    var isAvailable: Bool { component.isAvailable }
    var isActive: Bool { component.isSessionActive }
    var isRunning: Bool { component.isRunning }
    var isQueued: Bool { component.isQueued }
    var sourceURL: URL? { component.isAvailable ? component.sourceURL : nil }
    var licensesFolder: URL? { component.licensesFolder }
    func connect(host: String, preset: MoonlightPreset, options: BuiltinOptions) -> Bool {
        component.connect(host: host, settings: Self.settings(preset, options: options))
    }
    func show() { component.show() }
    func disconnect() { component.disconnect() }
    func sendWinL() -> Bool { component.lock() }

    /// Режимы окна Moonlight → MU Stream: весь экран — своё пространство (на экране с вырезом MU Stream сама берёт
    /// «без рамки», чтобы картинка заняла и полосу под вырезом), без рамки — поверх экрана, окно — окно.
    static func settings(_ preset: MoonlightPreset, options: BuiltinOptions) -> StreamWire.Settings {
        let window: StreamWire.Settings.Window
        switch preset.displayMode ?? .fullscreen {
        case .fullscreen: window = .space
        case .borderless: window = .cover
        case .windowed: window = .window
        }
        let codec = StreamWire.Settings.Codec(rawValue: options.codec.rawValue) ?? .auto
        var settings = StreamWire.Settings(width: preset.width, height: preset.height, fps: preset.fps, bitrateKbps: preset.bitrate,
                                           codec: codec, yuv444: options.yuv444, window: window)
        // Явно: число в пресете — выбор человека (и 25 000 тоже), «авто» — считает MU Stream.
        settings.customBitrate = preset.bitrate != MoonlightPreset.autoBitrate
        settings.keepScale = options.keepScale
        return settings
    }
}

/// Блокировка Windows через MU Link: `lock` и `ack` за 3 с (`LinkClient.lock`) — тому ПК списка, чей стрим открыт
/// (по адресу или его псевдониму из Moonlight). Такого ПК нет или он не на связи — nil: запасной путь, Win+L в стрим.
@MainActor
final class LinkLocker: PCLocking {
    func lockWithAck(host: String) async -> PCLockResult? {
        guard let id = PCPanelRules.rosterPC(PCRemoteCenter.model.pcs, host: host, aliases: PCStatusCenter.monitor.aliases(of: host)) else {
            // Адрес стрима записан не так, как у пары MU Link (или ПК не связан): видно в журнале, без адресов.
            Log.pcStatus.info("блокировка: ПК стрима не найден среди ПК MU Link — Win+L в стрим")  // l10n: data — строка журнала
            return nil
        }
        let client = PCRemoteCenter.client(for: id)
        guard case .online = client.state else {
            Log.pcStatus.info("блокировка: ПК стрима не на связи MU Link — Win+L в стрим")  // l10n: data — строка журнала
            return nil
        }
        return Self.map(await client.lock())
    }

    /// `ack` → подтверждено; нет связи или старый Share без `lock` → nil (запасной путь); иначе — без подтверждения.
    static func map(_ result: LinkClient.CommandResult) -> PCLockResult? {
        switch result {
        case .done: return .confirmed
        case .notConnected, .unsupported: return nil
        case .noAnswer: return .unconfirmed(L("ПК не подтвердил блокировку за 3 с"))
        case .failed(let why): return .unconfirmed(L("ПК не заблокировался (%@)", why))
        case .superseded: return .unconfirmed(L("ПК не подтвердил блокировку"))
        }
    }
}

/// Запасной путь «Отключиться»: Win+L в стрим через клавиатуру Mac в Moonlight (MOON-2). Подтверждения нет.
@MainActor
final class MoonlightWinLSender: PCStreamKeySending {
    func sendWinL() -> Bool {
        guard MoonlightSystem.frontPID != nil else { return false }
        MoonlightKeysService.shared.sendWinL()
        return true
    }
}
