import AppKit
import MUCore

/// Клавиатура Mac в Moonlight (MOON-2): включается настройкой, работает только когда впереди Moonlight.
/// Уровень перехвата — сеанс; `--moonlight-keys-tap=hid` — HID (выбор по прототипу). Пока идёт прототип
/// (`--moonlight-keys-probe`), сервис не включается: два перехвата заменяли бы одно и то же дважды.
@MainActor
package final class MoonlightKeysService: ObservableObject {
    package static let shared = MoonlightKeysService()

    @Published package private(set) var isRunning = false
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

    private init() {
        overrides = UserDefaults.standard.dictionary(forKey: Pref.moonlightKeysOverrides) as? [String: Bool] ?? [:]
        quitSendsAltF4 = UserDefaults.standard.string(forKey: Pref.moonlightKeysQuit) == "altF4"
        lastUserFrontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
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
            && MoonlightKeysProbe.current == nil && !AppEnvironment.isRunningTests
        guard wanted else {
            tap?.stop()
            tap = nil
            isRunning = false
            return
        }
        if tap == nil {
            let options = Self.options(defaults: .standard, arguments: arguments)
            var machine = MoonlightKeysMachine(enabled: enabledShortcuts)
            machine.reservedHandling = options.shot
            machine.controlMode = options.control
            let tap = MoonlightKeysTap(level: options.level, route: options.route, machine: machine)
            tap.reservedKeys = { [weak self] in self?.reservedKeys() ?? [] }
            tap.onHotKey = { [weak self] id in self?.runHotKey(id) }
            self.tap = tap
            Log.moonlight.info("клавиши Moonlight: включено, перехват \(options.level.rawValue, privacy: .public), Ctrl \(options.control.rawValue, privacy: .public), скриншот \(options.shot.rawValue, privacy: .public)")
        }
        applyConfig()
        isRunning = tap?.start() ?? false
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
        guard let launch = MoonlightProbeOptions.parse(arguments + [MoonlightProbeOptions.flag]) else { return options }
        let present = { (key: String) in arguments.contains { $0.hasPrefix(key + "=") } }
        if present("--moonlight-keys-tap") { options.level = launch.level }
        if present("--moonlight-keys-post") { options.route = launch.route }
        if present("--moonlight-keys-shot") { options.shot = launch.shot }
        if present("--moonlight-keys-ctrl") { options.control = launch.control }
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
    func sendImage(_ image: CGImage)
}

/// Снимок экрана Mac Utils, сделанный поверх Moonlight (дополнение 28.11): в буфер Mac (как всегда) и в буфер ПК.
@MainActor
package enum MoonlightScreenshot {
    package static weak var sink: PCClipboardSink?
    package static let notLinkedText = "Скопировано на Mac. На ПК — после связи с Mac Utils Share"
    package static let linkedText = "Скопировано на Mac и на ПК"

    /// Подпись тоста: nil — снимок не для ПК (впереди был не Moonlight), обычная подпись.
    package static func delivered(_ image: CGImage, moonlightWasFront: Bool) -> String? {
        delivered(image, moonlightWasFront: moonlightWasFront, sink: sink)
    }

    package static func delivered(_ image: CGImage, moonlightWasFront: Bool, sink: PCClipboardSink?) -> String? {
        guard moonlightWasFront else { return nil }
        guard let sink, sink.isLinked else { return notLinkedText }
        sink.sendImage(image)
        return linkedText
    }
}
