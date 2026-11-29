import CoreGraphics
import Foundation
import MUPCStatus

/// Итог блокировки Windows при «Отключиться».
package enum PCLockResult: Equatable, Sendable {
    /// ПК подтвердил (`ack` MU Link за 3 с).
    case confirmed
    /// Отправлено, но подтверждения нет (Win+L в стрим или ПК не ответил) — «ПК может быть не заблокирован».
    case unconfirmed(String)
    /// Блокировать нечем (нет MU Link и запасного пути).
    case unavailable
}

/// Блокировка Windows с подтверждением — MU Link (`lock` → `ack` за 3 с). Связка — в приложении (`LinkClient.lock`).
package protocol PCLocking: AnyObject {
    /// nil — MU Link не на связи; иначе итог за ≤ 3 с.
    @MainActor func lockWithAck() async -> PCLockResult?
}

/// Запасной путь: Win+L в окно стрима (MOON-2, `MUMoonlightKeys`, #231). Подтверждения нет.
/// Подключается в приложении после слияния #231; до этого — nil.
package protocol PCStreamKeySending: AnyObject {
    /// Послать Win+L в Moonlight; false — нечем (Moonlight не впереди, нет доступа).
    @MainActor func sendWinL() -> Bool
}

/// Moonlight на этом Mac: запуск, вывод вперёд, `quit`, окно стрима. Настоящий — `MoonlightApp`, в тестах — подделка.
package protocol MoonlightControlling: AnyObject {
    @MainActor var isRunning: Bool { get }
    @MainActor var isInstalled: Bool { get }
    @MainActor func activate()
    /// `/usr/bin/open` с этими аргументами (`DesktopLaunch.arguments`: `-n -a Moonlight --args stream …`).
    @MainActor func launch(_ openArguments: [String]) -> Bool
    /// Бинарник Moonlight с `quit <хост>`: завершить приложение на ПК.
    @MainActor func quit(_ arguments: [String])
    /// Закрыть Moonlight на Mac (зависший стрим, или `quit` не помог).
    @MainActor func terminate()
    /// Рамка настоящего окна стрима (координаты AppKit); nil — окна нет. Для переноса и выбора монитора.
    @MainActor func streamWindowFrame() -> CGRect?
    /// Для плашки: окно или, если его нет, а Moonlight впереди, — экран, на котором он.
    @MainActor func overlayFrame() -> CGRect?
    /// Поставить окно стрима на монитор в режиме; false — не вышло.
    @MainActor func place(on screen: DesktopScreen, mode: MoonlightPreset.DisplayMode) -> Bool
}

extension MoonlightControlling {
    @MainActor package func overlayFrame() -> CGRect? { streamWindowFrame() }
}

/// «Рабочий стол ПК»: открыть стрим с пресетом на нужном мониторе, перенести, отключиться (сначала блокировка Windows).
@MainActor
package final class DesktopSession: ObservableObject {
    /// Сколько ждать окно стрима после запуска, чтобы поставить его на монитор.
    package static let placeTimeout: TimeInterval = 20
    /// После `quit` подождать, пока Moonlight закроется сам; потом — закрыть.
    package static let quitGrace: TimeInterval = 4
    /// Перед новым запуском ждать, пока закроется уже запущенный Moonlight.
    package static let relaunchTimeout: TimeInterval = 5

    private let monitor: PCStatusMonitor
    private let moonlight: MoonlightControlling
    private let defaults: UserDefaults
    private let screens: () -> [DesktopScreen]
    private let cursor: () -> CGPoint
    private let log: (String) -> Void
    /// Общий журнал `pc-desktop` (public, без адресов).
    private let trace: (String) -> Void
    private let moonlightPrefs: MoonlightPrefs.Reader
    private let sleep: (TimeInterval) async -> Void
    package weak var locker: PCLocking?
    package weak var keySender: PCStreamKeySending?
    /// Сообщить человеку (тост приложения): заголовок и подпись.
    package var notify: ((String, String?) -> Void)?

    /// Пресет, с которым открыт текущий стрим (для плашки).
    @Published package private(set) var activePreset: MoonlightPreset?
    @Published package private(set) var disconnecting = false
    /// Лист «Рабочий стол ПК» открыт («Настроить» на «Windows-ПК» или «Пресеты…»).
    @Published package var settingsShown = false
    /// Перезапуск Moonlight с новым пресетом (закрыть → дождаться → открыть); тесты ждут его.
    package private(set) var relaunchTask: Task<Void, Never>?

    package init(monitor: PCStatusMonitor, moonlight: MoonlightControlling, defaults: UserDefaults = .standard,
                 screens: @escaping () -> [DesktopScreen], cursor: @escaping () -> CGPoint,
                 sleep: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
                 log: @escaping (String) -> Void = { _ in }, trace: @escaping (String) -> Void = PCDesktopLog.system,
                 moonlightPrefs: @escaping MoonlightPrefs.Reader = MoonlightPrefs.system) {
        self.monitor = monitor; self.moonlight = moonlight; self.defaults = defaults
        self.screens = screens; self.cursor = cursor; self.sleep = sleep; self.log = log
        self.trace = trace; self.moonlightPrefs = moonlightPrefs
    }

    // MARK: - Пресеты

    package var vdd: [VDDResolution] { PCDesktopPrefs.vdd(in: defaults) }
    package var presets: [DesktopPreset] { PCDesktopPrefs.presets(in: defaults) }
    package var defaultMode: MoonlightPreset.DisplayMode { PCDesktopPrefs.displayMode(in: defaults) }

    /// Монитор, где откроется стрим (по настройке «Где открывать»).
    package var targetScreen: DesktopScreen? {
        DesktopLayout.pick(PCDesktopPrefs.screenChoice(in: defaults), screens: screens(), cursor: cursor())
    }

    /// Пресеты для вкладки «ПК» и «Подключить»: разрешение уже выбрано под монитор.
    package func resolvedPresets() -> [MoonlightPreset] {
        let screen = targetScreen, vdd = vdd, mode = defaultMode
        return presets.map { DesktopLayout.resolve($0, vdd: vdd, screen: screen, defaultMode: mode) }
    }

    package func savePresets(_ list: [DesktopPreset]) {
        PCDesktopPrefs.save(list, in: defaults)
        monitor.presetsChanged()
        objectWillChange.send()
    }

    // MARK: - Открыть

    package enum OpenResult: Equatable { case launched(String), relaunched(String), broughtToFront, notInstalled, noAddress, badPreset, failed }

    /// ⌃⌥⌘W, кнопка и чипы во вкладке «ПК», пункт в ⌥Tab: одно нажатие — Moonlight сразу подключается с пресетом.
    /// Стрим с этим пресетом уже открыт — окно вперёд. Moonlight запущен иначе (вручную, другой пресет) — закрыть и открыть заново:
    /// запущенному Moonlight `open --args` не доходят.
    @discardableResult
    package func open(_ preset: MoonlightPreset? = nil) -> OpenResult {
        let preset = preset ?? monitor.selectedPreset
        let running = moonlight.isRunning
        if relaunchTask != nil {
            trace("нажатие во время перезапуска Moonlight — жду его")
            return .broughtToFront
        }
        if DesktopLaunch.plan(running: running, active: activePreset, wanted: preset) == .bringToFront {
            moonlight.activate()
            trace("«\(preset.name)» \(preset.width)×\(preset.height) · \(preset.fps) уже открыт — вывожу Moonlight вперёд")
            log("Moonlight уже открыт — вывожу вперёд")
            return .broughtToFront
        }
        guard moonlight.isInstalled else {
            trace("Moonlight не установлен")
            notify?("Moonlight не установлен", "Установите Moonlight и добавьте в него ПК"); return .notInstalled
        }
        guard let host = monitor.target?.host else {
            trace("адрес ПК не задан")
            notify?("Адрес ПК не задан", "Задайте его на странице «Windows-ПК»"); return .noAddress
        }
        guard let base = monitor.connectArguments(preset) else {
            trace("пресет «\(preset.name)» вне пределов — не запускаю")
            notify?("Пресет «\(preset.name)» не подходит", "Разрешение, к/с или битрейт вне пределов — исправьте его в «Рабочем столе ПК»")
            return .badPreset
        }
        let args = DesktopLaunch.arguments(base)
        let line = MoonlightCommand.shellLine(args)
        let shown = DesktopLaunch.redacted(args, host: host)
        switch DesktopLaunch.hasApp(MoonlightCommand.app, in: DesktopLaunch.appNames(read: moonlightPrefs)) {
        case false?: trace("в Moonlight нет приложения «\(MoonlightCommand.app)» у ПК — Moonlight скажет «Failed to find application»")
        case true?, nil: break
        }
        guard running else { return launchNow(args, preset: preset, line: line, shown: shown) }
        let why = activePreset.map { "стрим «\($0.name)» \($0.width)×\($0.height)" } ?? "открыт не «Рабочим столом ПК»"
        trace("Moonlight уже запущен (\(why)) — закрываю и открываю «\(preset.name)»: \(shown)")
        relaunchTask = Task { [weak self] in
            await self?.relaunch(args, preset: preset, line: line, shown: shown)
            self?.relaunchTask = nil
        }
        return .relaunched(line)
    }

    /// Для самопроверки: команда по нажатию, если Moonlight не запущен и если уже запущен. nil — нет адреса или пресет негодный.
    package func launchPreview(_ preset: MoonlightPreset) -> (notRunning: String, running: String)? {
        guard let base = monitor.connectArguments(preset) else { return nil }
        let line = MoonlightCommand.shellLine(DesktopLaunch.arguments(base))
        return (line, "закрыть Moonlight (ждать ≤ \(Int(Self.relaunchTimeout)) с) → \(line); если уже открыт «\(preset.name)» — только вывести вперёд")
    }

    /// Приложение «Desktop» среди приложений ПК в Moonlight; nil — Moonlight их ещё не получил.
    package var desktopAppKnown: Bool? { DesktopLaunch.hasApp(MoonlightCommand.app, in: DesktopLaunch.appNames(read: moonlightPrefs)) }

    /// Moonlight сейчас запущен (самопроверка — только чтение).
    package var moonlightRunning: Bool { moonlight.isRunning }

    /// Закрыть запущенный Moonlight, дождаться (≤ `relaunchTimeout`) и открыть с пресетом.
    private func relaunch(_ args: [String], preset: MoonlightPreset, line: String, shown: String) async {
        activePreset = nil
        moonlight.terminate()
        for _ in 0..<Int(Self.relaunchTimeout / 0.25) where moonlight.isRunning { await sleep(0.25) }
        if moonlight.isRunning { trace("Moonlight не закрылся за \(Int(Self.relaunchTimeout)) с — открываю новый экземпляр (open -n)") }
        _ = launchNow(args, preset: preset, line: line, shown: shown)
    }

    private func launchNow(_ args: [String], preset: MoonlightPreset, line: String, shown: String) -> OpenResult {
        guard moonlight.launch(args) else {
            trace("open не запустил Moonlight: \(shown)")
            notify?("Не удалось открыть Moonlight", nil); return .failed
        }
        activePreset = preset
        log("рабочий стол ПК: \(line)")
        trace("запуск «\(preset.name)»: \(shown)")
        if let screen = targetScreen {
            let mode = preset.displayMode ?? defaultMode
            Task { await self.placeWhenReady(on: screen, mode: mode) }
        }
        return .launched(line)
    }

    /// Дождаться окна стрима и поставить его на монитор.
    package func placeWhenReady(on screen: DesktopScreen, mode: MoonlightPreset.DisplayMode) async {
        // Попытки по 0,5 с, а не часы: в тестах пауза мгновенная.
        for _ in 0..<Int(Self.placeTimeout / 0.5) {
            if moonlight.streamWindowFrame() != nil {
                if DesktopLayout.screen(of: moonlight.streamWindowFrame() ?? .zero, screens: screens())?.id != screen.id {
                    log(moonlight.place(on: screen, mode: mode) ? "окно стрима — на «\(screen.name)»" : "окно стрима не перенести (нет доступа?)")
                }
                return
            }
            await sleep(0.5)
        }
        log("окно стрима не появилось за \(Int(Self.placeTimeout)) с")
    }

    // MARK: - На другой монитор

    /// Следующий монитор; один монитор — false.
    @discardableResult
    package func moveToNextScreen() -> Bool {
        let all = screens()
        // Нажали на плашке: стрим виден — монитор по окну, а без окна (весь экран в своём Space) — по экрану плашки.
        let current = moonlight.overlayFrame().flatMap { DesktopLayout.screen(of: $0, screens: all) }
        guard let next = DesktopLayout.next(after: current, screens: all) else { return false }
        let ok = moonlight.place(on: next, mode: activePreset?.displayMode ?? defaultMode)
        log(ok ? "окно стрима — на «\(next.name)»" : "окно стрима не перенести")
        return ok
    }

    /// Мониторы поменялись: окна стрима не видно ни на одном — на встроенный.
    package func screensChanged() {
        guard moonlight.isRunning, let frame = moonlight.streamWindowFrame() else { return }
        let all = screens()
        guard DesktopLayout.screen(of: frame, screens: all) == nil, let builtin = all.first(where: \.isBuiltin) ?? all.first else { return }
        log("монитор отключили — окно стрима на «\(builtin.name)»")
        _ = moonlight.place(on: builtin, mode: activePreset?.displayMode ?? defaultMode)
    }

    // MARK: - Отключиться

    /// Сначала блокировка Windows (MU Link с подтверждением, иначе Win+L в стрим), потом `quit` и закрытие стрима.
    @discardableResult
    package func disconnect() async -> PCLockResult? {
        guard !disconnecting else { return nil }
        disconnecting = true
        defer { disconnecting = false; activePreset = nil }
        var lock: PCLockResult?
        if PCDesktopPrefs.bool(PCDesktopPrefs.lockOnDisconnect, in: defaults) {
            lock = await lockWindows()
            switch lock {
            case .confirmed?: log("Windows заблокирована (подтверждено)")
            case .unconfirmed(let why)?:
                log("блокировка не подтверждена: \(why)")
                notify?("ПК может быть не заблокирован", why)
            case .unavailable?, nil:
                log("блокировать нечем")
                notify?("ПК может быть не заблокирован", "Нет связи с Mac Utils Share, а Win+L в стрим недоступен")
            }
        }
        closeStream()
        return lock
    }

    /// MU Link: `lock` и `ack` за 3 с. Нет связи или не подтвердил — Win+L в стрим (без подтверждения).
    package func lockWindows() async -> PCLockResult {
        var why = "Нет связи с Mac Utils Share"
        if let locker, let result = await locker.lockWithAck() {
            if result == .confirmed { return .confirmed }
            if case .unconfirmed(let text) = result { why = text }
        }
        if keySender != nil, moonlight.isRunning {
            // Win+L уходит только в окно Moonlight впереди (кнопка во вкладке «ПК» или сочетание — Moonlight мог быть сзади).
            moonlight.activate()
            await sleep(0.4)
        }
        if let keySender, keySender.sendWinL() {
            // Дать Win+L дойти до ПК до закрытия стрима.
            await sleep(0.6)
            return .unconfirmed("\(why) — отправлено Win+L в стрим, подтверждения нет")
        }
        return why == "Нет связи с Mac Utils Share" ? .unavailable : .unconfirmed(why)
    }

    /// `Moonlight quit "<хост>"`, затем — если Moonlight не закрылся сам — закрыть.
    package func closeStream() {
        if let host = monitor.target?.host, let args = MoonlightCommand.quitArguments(host: host) {
            moonlight.quit(args)
            log("Moonlight \(MoonlightCommand.shellLine(args).dropFirst(5))")
        }
        Task {
            await sleep(Self.quitGrace)
            if moonlight.isRunning { moonlight.terminate(); log("Moonlight закрыт") }
        }
    }

    /// Moonlight закрыли (сам человек или `quit`) — стрима «Рабочего стола ПК» больше нет.
    package func moonlightClosed() {
        guard !moonlight.isRunning else { return }
        activePreset = nil
    }

    /// ПК пропал — зависшее окно Moonlight закрыть (настройка «Закрывать зависший стрим»).
    /// Закрывается только стрим, открытый «Рабочим столом ПК» (`activePreset`): Moonlight со списком хостов или стрим
    /// другого ПК не трогаем.
    package func pcGone() {
        guard PCDesktopPrefs.bool(PCDesktopPrefs.closeHung, in: defaults), moonlight.isRunning, activePreset != nil else { return }
        log("ПК пропал — закрываю зависший стрим")
        moonlight.terminate()
        activePreset = nil
    }
}
