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
    /// Последняя программа впереди, кроме самой Mac Utils (во время снимка впереди окна захвата Mac Utils).
    package private(set) var lastUserFrontBundleID: String?

    private var tap: MoonlightKeysTap?
    private var activation: NSObjectProtocol?
    /// Петля своих событий выключила перехват — до перезапуска Mac Utils не включать снова (на странице — своя строка).
    @Published package private(set) var loopTripped = false

    private init() {
        overrides = UserDefaults.standard.dictionary(forKey: Pref.moonlightKeysOverrides) as? [String: Bool] ?? [:]
        quitSendsAltF4 = UserDefaults.standard.string(forKey: Pref.moonlightKeysQuit) == "altF4"
        lastUserFrontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        MoonlightFrontDetector.shared.onTargetRunningChanged = { [weak self] running in
            Log.moonlight.info("клавиши Moonlight: Moonlight \(running ? "запущен — перехват ставлю" : "вышел — перехват снимаю", privacy: .public)")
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
            tap.onLoop = { [weak self] in
                self?.loopTripped = true
                self?.sync()
            }
            self.tap = tap
            Log.moonlight.info("клавиши Moonlight: включено — \(Self.summary(options), privacy: .public)")
        }
        applyConfig()
        isTapActive = tap?.start() ?? false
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
        tap?.machine.enabled = enabledShortcuts
        tap?.machine.quitSendsAltF4 = quitSendsAltF4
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
    package static let notLinkedText = "Скопировано на Mac. На ПК — после связи с Mac Utils Share"
    package static let updateShareText = "Скопировано на Mac. Чтобы и на ПК — обновите Mac Utils Share на ПК"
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
