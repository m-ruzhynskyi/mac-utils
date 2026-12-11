import AppKit
import MUCore

/// Клавиатура Mac в Moonlight (MOON-2): включается настройкой, работает только когда впереди Moonlight. Перехват
/// клавиатуры создаётся, только пока Moonlight запущен, и снимается после его выхода (ревью #231): без Moonlight Mac Utils
/// клавиатуру не перехватывает. Пока идёт прототип (`--moonlight-keys-probe`), сервис не включается.
@MainActor
package final class MoonlightKeysService: ObservableObject {
    package static let shared = MoonlightKeysService()

    /// Включено и есть «Универсальный доступ» (перехват появится, когда запустится Moonlight) — для строки состояния.
    @Published package private(set) var isRunning = false
    /// Перехват клавиатуры сейчас стоит (Moonlight запущен).
    package private(set) var isTapActive = false
    @Published package private(set) var overrides: [String: Bool]
    @Published package private(set) var quitSendsAltF4: Bool
    /// Горячие клавиши Mac Utils (скриншот и др.), текущие значения из настроек — даёт приложение.
    package var reservedKeys: () -> [MoonlightReservedKey] = { [] }
    /// Своя горячая клавиша поймана перехватом (`--moonlight-keys-shot=capture`) — выполнить действие; даёт приложение.
    package var runHotKey: (UInt32) -> Void = { _ in }
    /// ⌘Tab при Moonlight впереди — переключатель программ Mac (системный SDL выключил); даёт приложение.
    package var runMac: (MoonlightMacAction) -> Void = { _ in }
    /// Переключатель программ Mac открыт — клавиши ему как есть; даёт приложение.
    package var bypass: () -> Bool = { false }
    /// Последняя программа впереди, кроме самой Mac Utils (во время снимка впереди окна захвата Mac Utils).
    package private(set) var lastUserFrontBundleID: String?

    private var tap: MoonlightKeysTap?
    /// Горячие клавиши Mac Utils и ⌘Tab на уровне сеанса (Logi вбрасывает туда), когда замена на HID.
    private var sessionTap: MoonlightKeysTap?
    private var activation: NSObjectProtocol?
    /// Петля своих событий выключила перехват — до перезапуска Mac Utils не включать снова (на странице — своя строка).
    @Published package private(set) var loopTripped = false

    private init() {
        overrides = Self.savedOverrides(.standard)
        quitSendsAltF4 = Self.savedQuitSendsAltF4(.standard)
        lastUserFrontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        MoonlightFrontDetector.shared.onTargetRunningChanged = { [weak self] running in
            Log.moonlight.notice("клавиши Moonlight: Moonlight \(running ? "запущен — перехват ставлю" : "вышел — перехват снимаю", privacy: .public)")
            self?.sync()
        }
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                       object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let app, app.processIdentifier != getpid() else { return }
                self?.lastUserFrontBundleID = app.bundleIdentifier
            }
        }
    }

    /// ⌘Q по умолчанию — Alt+F4 на ПК (тест 321925a: «⌘Q не работает»); «Ничего» — только если выбрали сами.
    package static func quitSendsAltF4(_ saved: String?) -> Bool { saved != "none" }

    /// Вкл/выкл замен со страницы «Клавиатура» (id → Bool) — их читают и сервис, и прототип.
    package static func savedOverrides(_ defaults: UserDefaults) -> [String: Bool] {
        defaults.dictionary(forKey: Pref.moonlightKeysOverrides) as? [String: Bool] ?? [:]
    }

    /// ⌘Q со страницы «Клавиатура»: Alt+F4 или «Ничего».
    package static func savedQuitSendsAltF4(_ defaults: UserDefaults) -> Bool {
        quitSendsAltF4(defaults.string(forKey: Pref.moonlightKeysQuit))
    }

    package var enabledShortcuts: Set<String> { MoonlightShortcut.enabled(overrides: overrides) }

    package func isEnabled(_ shortcut: MoonlightShortcut) -> Bool { enabledShortcuts.contains(shortcut.id) }

    package func setEnabled(_ shortcut: MoonlightShortcut, _ on: Bool) {
        overrides[shortcut.id] = on == shortcut.enabledByDefault ? nil : on
        UserDefaults.standard.set(overrides, forKey: Pref.moonlightKeysOverrides)
        applyConfig()
    }

    package func setQuitSendsAltF4(_ on: Bool) {
        quitSendsAltF4 = on
        UserDefaults.standard.set(on ? "altF4" : "none", forKey: Pref.moonlightKeysQuit)
        applyConfig()
    }

    /// Впереди (перед снимком) был Moonlight — снимок для ПК.
    package var moonlightWasFront: Bool { lastUserFrontBundleID == MoonlightKeys.bundleID }

    package func sync(arguments: [String] = CommandLine.arguments) {
        let wanted = UserDefaults.standard.bool(forKey: Pref.moonlightKeys) && Permissions.accessibility
            && MoonlightKeysProbe.current == nil && !AppEnvironment.isRunningTests && !loopTripped
        isRunning = wanted
        guard wanted, MoonlightFrontDetector.shared.isTargetRunning else {
            if tap != nil { Log.moonlight.info("клавиши Moonlight: перехват снят") }
            tap?.stop()
            tap = nil
            sessionTap?.stop()
            sessionTap = nil
            isTapActive = false
            return
        }
        if tap == nil {
            let options = Self.options(defaults: .standard, arguments: arguments)
            var machine = MoonlightKeysMachine(enabled: enabledShortcuts, commandMode: options.commandMode)
            machine.reservedHandling = options.shot
            machine.controlMode = options.control
            let tap = MoonlightKeysTap(level: options.level, route: options.route, machine: machine)
            tap.reservedKeys = { [weak self] in self?.reservedKeys() ?? [] }
            tap.onHotKey = { [weak self] id in self?.runHotKey(id) }
            tap.onMac = { [weak self] action in
                Log.moonlight.info("клавиши Moonlight: ⌘Tab — переключатель программ Mac\(action.reverse ? " (обратно)" : "", privacy: .public)")
                self?.runMac(action)
            }
            tap.bypass = { [weak self] in self?.bypass() ?? false }
            tap.onEvent = { stroke, action in
                if let line = Self.altTabLine(stroke, action) { Log.moonlight.info("клавиши Moonlight: \(line, privacy: .public)") }
            }
            tap.onLoop = { [weak self] in
                self?.loopTripped = true
                self?.sync()
            }
            self.tap = tap
            sessionTap = MoonlightKeysTap.sessionHotKeys(for: tap)
            Log.moonlight.notice("клавиши Moonlight: включено — \(Self.summary(options), privacy: .public)")
        }
        applyConfig()
        let wasActive = isTapActive
        isTapActive = tap?.start() ?? false
        let sessionStarted = isTapActive ? sessionTap?.start() : nil
        if !wasActive || !isTapActive {
            Log.moonlight.notice("клавиши Moonlight: \(Self.startLine(main: self.isTapActive, session: sessionStarted), privacy: .public)")
        }
    }

    /// Строка журнала на нажатие ⌥Tab (с ⇧ — тоже), пока впереди Moonlight; nil — не ⌥Tab или его отпускание.
    package nonisolated static func altTabLine(_ stroke: KeyStroke, _ action: MoonlightKeyAction) -> String? {
        let mods = KeyMods(flags: stroke.flags).subtracting(.shift)
        guard stroke.kind == .down, stroke.keyCode == KeyCode.tab, mods == .option else { return nil }
        let name = KeyFlags.has(stroke.flags, KeyFlags.shift) ? "⇧⌥Tab" : "⌥Tab"
        switch action {
        case let .replace(list) where list.contains { $0.kind == .down && $0.keyCode == KeyCode.tab }:
            return "\(name): шаг отправлен тапом"
        case .replace:
            return "\(name): автоповтор поглощён"
        default:
            return "\(name): пропущен (правило выкл)"
        }
    }

    /// Строка журнала о запуске перехватов: основной и второй (сеанс — горячие клавиши Mac Utils и ⌘Tab из Logi).
    package static func startLine(main: Bool, session: Bool?) -> String {
        let sessionText = session.map { $0 ? "второй (сеанс, горячие клавиши и ⌘Tab) запущен" : "второй (сеанс) НЕ запущен" } ?? "второго нет"
        return "перехват \(main ? "запущен" : "НЕ запущен"), \(sessionText)"
    }

    /// Итоговая комбинация для журнала: перехват, Ctrl, свои события, ⌘, скриншот.
    package static func summary(_ options: MoonlightProbeOptions) -> String {
        "перехват \(options.level.rawValue), Ctrl \(options.control.rawValue), свои события \(options.route.rawValue), ⌘ \(options.commandMode.rawValue), скриншот \(options.shot.rawValue)"
    }

    /// Уровень перехвата, путь своих событий и режим горячих клавиш Mac Utils: внутренние настройки (`Pref.moonlightKeysTap` …),
    /// ключ запуска важнее. Значения по умолчанию (`MoonlightProbeOptions()`) — до результата проверки пользователя.
    package static func options(defaults: UserDefaults, arguments: [String]) -> MoonlightProbeOptions {
        var options = MoonlightProbeOptions()
        if let level = defaults.string(forKey: Pref.moonlightKeysTap).flatMap(MoonlightKeysTap.Level.init(rawValue:)) { options.level = level }
        if let route = defaults.string(forKey: Pref.moonlightKeysPost).flatMap(MoonlightPostRoute.init(rawValue:)) { options.route = route }
        if let shot = defaults.string(forKey: Pref.moonlightKeysShot).flatMap(ReservedHandling.init(rawValue:)) { options.shot = shot }
        if let control = defaults.string(forKey: Pref.moonlightKeysCtrl).flatMap(MoonlightKeysMachine.ControlMode.init(rawValue:)) {
            options.control = control
        }
        if let command = defaults.string(forKey: Pref.moonlightKeysCmd).flatMap(MoonlightKeysMachine.CommandMode.init(rawValue:)) {
            options.commandMode = command
        }
        guard let launch = MoonlightProbeOptions.parse(arguments + [MoonlightProbeOptions.flag]) else { return options }
        let present = { (key: String) in arguments.contains { $0.hasPrefix(key + "=") } }
        if present("--moonlight-keys-tap") { options.level = launch.level }
        if present("--moonlight-keys-post") { options.route = launch.route }
        if present("--moonlight-keys-shot") { options.shot = launch.shot }
        if present("--moonlight-keys-ctrl") { options.control = launch.control }
        if present("--moonlight-keys-cmd") { options.commandMode = launch.commandMode }
        return options
    }

    /// Win+L в стрим выбранным путём (для «Отключиться» в MOON-6 и кнопок).
    package func sendWinL() {
        guard let pid = MoonlightSystem.frontPID else {
            Log.moonlight.info("клавиши Moonlight: Win+L не отправлено: Moonlight не впереди")
            return
        }
        let route = Self.options(defaults: .standard, arguments: CommandLine.arguments).route
        MoonlightSystem.post(MoonlightShortcut.winL, route: route, pid: pid)
        Log.moonlight.info("клавиши Moonlight: Win+L отправлено (\(route.rawValue, privacy: .public))")
    }

    private func applyConfig() {
        for tap in [tap, sessionTap].compactMap({ $0 }) {
            tap.machine.enabled = enabledShortcuts
            tap.machine.quitSendsAltF4 = quitSendsAltF4
        }
        // Пока идёт прототип, сервис выключен — выключатели страницы должны действовать и на него.
        MoonlightKeysProbe.current?.apply(overrides: overrides, quitSendsAltF4: quitSendsAltF4)
    }
}

/// Буфер ПК (MU Link, другой разработчик): «снимок готов» → картинка в буфер ПК. Пока связи нет — никого нет.
@MainActor
package protocol PCClipboardSink: AnyObject {
    var isLinked: Bool { get }
    /// ПК на связи, но его Mac Utils Share старый и картинки в буфер не принимает.
    var needsUpdate: Bool { get }
    func sendImage(_ image: CGImage)
}

extension PCClipboardSink {
    package var needsUpdate: Bool { false }
}

/// Снимок экрана Mac Utils, сделанный поверх Moonlight (дополнение 28.11): в буфер Mac (как всегда) и в буфер ПК.
@MainActor
package enum MoonlightScreenshot {
    package static weak var sink: PCClipboardSink?
    package static var notLinkedText: String { "Скопировано на Mac. На ПК — после связи с \(PCAppName.current)" }
    package static var updateShareText: String { "Скопировано на Mac. Чтобы и на ПК — обновите \(PCAppName.current) на ПК" }
    package static let linkedText = "Скопировано на Mac и на ПК"

    /// Подпись тоста: nil — снимок не для ПК (впереди был не Moonlight), обычная подпись.
    package static func delivered(_ image: CGImage, moonlightWasFront: Bool) -> String? {
        delivered(image, moonlightWasFront: moonlightWasFront, sink: sink)
    }

    package static func delivered(_ image: CGImage, moonlightWasFront: Bool, sink: PCClipboardSink?) -> String? {
        guard moonlightWasFront else { return nil }
        guard let sink, sink.isLinked else { return sink?.needsUpdate == true ? updateShareText : notLinkedText }
        sink.sendImage(image)
        return linkedText
    }
}
