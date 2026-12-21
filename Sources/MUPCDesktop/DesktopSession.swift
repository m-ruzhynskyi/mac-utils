import CoreGraphics
import MUCore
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
    /// Заблокировать ПК с этим адресом (ПК стрима). nil — такого ПК нет среди связанных по MU Link или он не на связи:
    /// тогда запасной путь, Win+L в стрим. Иначе итог за ≤ 3 с.
    @MainActor func lockWithAck(host: String) async -> PCLockResult?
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
    /// После `open -n` столько ждать, пока Moonlight появится среди запущенных: повторное нажатие второй не запускает.
    package static let startingTimeout: TimeInterval = 10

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
    private let now: () -> Date
    package weak var locker: PCLocking?
    package weak var keySender: PCStreamKeySending?
    /// Встроенный стрим (MU Stream). Используется, только если в настройках выбран «Встроенный» и компонент есть.
    package weak var builtin: BuiltinStreaming?
    /// Сообщить человеку (тост приложения): заголовок и подпись.
    package var notify: ((String, String?) -> Void)?

    /// Пресет, с которым открыт текущий стрим (для плашки).
    @Published package private(set) var activePreset: MoonlightPreset? {
        didSet { if activePreset == nil { activeVia = nil; activeTarget = nil } }
    }
    /// ПК текущего стрима: строка вкладки «ПК» открывает рабочий стол своего ПК, не только основного (`monitor.target`).
    @Published package private(set) var activeTarget: PCTarget? {
        didSet {
            if !PCTarget.sameHost(activeTarget?.host, oldValue?.host) { otherReachable = nil }
            if activeTarget != nil, oldValue == nil || !PCTarget.sameHost(activeTarget?.host, oldValue?.host) {
                activeSince = now()
                silentLinkLogged = false
            }
        }
    }
    /// «Молчит по MU Link с начала стрима» уже в журнале — раз на стрим, а не на каждое обновление строки (≈ 5 с).
    private var silentLinkLogged = false
    /// Когда начался стрим текущего ПК: MU Link, замолчавший раньше, — не признак зависшего стрима.
    private var activeSince: Date?
    /// На связи ли ПК стрима, если он не основной (о нём знает его строка во вкладке «ПК», а не монитор). nil — неизвестно.
    @Published package private(set) var otherReachable: Bool?
    /// Чем открыт текущий стрим «Рабочего стола ПК»; nil — ничем (или Moonlight открыт не Mac Utils).
    private var activeVia: DesktopOpener?
    @Published package private(set) var disconnecting = false
    /// Лист «Рабочий стол ПК» открыт («Настроить» на «Windows-ПК» или «Пресеты…»).
    @Published package var settingsShown = false
    /// Перезапуск Moonlight с новым пресетом (закрыть → дождаться → открыть); тесты ждут его.
    package private(set) var relaunchTask: Task<Void, Never>?
    /// ПК (нормализованный адрес), о которых уже сказали «не найден в Moonlight» — не повторять при каждом ⌃⌥⌘W.
    private var noticedUnknown: Set<String> = []
    /// Когда ушёл `open -n`: пока Moonlight не появился среди запущенных (≤ `startingTimeout`), запуск идёт.
    private var startedAt: Date?
    /// Спросить человека в окне Mac Utils (тост с двумя кнопками). nil — не спрашиваем, только выводим Moonlight вперёд.
    package var ask: ((ReconnectQuestion) -> Void)?

    package init(monitor: PCStatusMonitor, moonlight: MoonlightControlling, defaults: UserDefaults = .standard,
                 screens: @escaping () -> [DesktopScreen], cursor: @escaping () -> CGPoint,
                 sleep: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
                 log: @escaping (String) -> Void = { _ in }, trace: @escaping (String) -> Void = PCDesktopLog.system,
                 moonlightPrefs: @escaping MoonlightPrefs.Reader = MoonlightPrefs.system, now: @escaping () -> Date = Date.init) {
        self.monitor = monitor; self.moonlight = moonlight; self.defaults = defaults
        self.screens = screens; self.cursor = cursor; self.sleep = sleep; self.log = log
        self.trace = trace; self.moonlightPrefs = moonlightPrefs; self.now = now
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
        // «По монитору»: встроенному — родное разрешение панели, Moonlight — как было, пиксели экрана.
        let screen = targetScreen, vdd = vdd, mode = defaultMode, native = usesBuiltin != nil
        return presets.map { DesktopLayout.resolve($0, vdd: vdd, screen: screen, defaultMode: mode, native: native) }
    }

    package func savePresets(_ list: [DesktopPreset]) {
        PCDesktopPrefs.save(list, in: defaults)
        monitor.presetsChanged()
        objectWillChange.send()
    }

    // MARK: - Открыть

    package enum OpenResult: Equatable {
        case launched(String), relaunched(String), broughtToFront, notInstalled, noAddress, badPreset, failed
        /// Moonlight открыт не Mac Utils — спросили «Переподключить / Только показать».
        case asked
        /// Запуск или перезапуск уже идёт — повтор пропущен.
        case busy
    }

    /// Откуда нажатие. ⌃⌥⌘W и пункт в ⌥Tab при открытом Moonlight только выводят его вперёд — возврат в стрим его не рвёт.
    /// Кнопка «Рабочий стол ПК», чип пресета, «Подключить» в тосте — явный выбор пресета: можно переподключить.
    package enum OpenSource: Equatable { case shortcut, press }

    /// ⌃⌥⌘W, кнопка и чипы во вкладке «ПК», пункт в ⌥Tab: одно нажатие — Moonlight сразу подключается с пресетом.
    /// `source` по умолчанию: пресет передан — нажатие кнопки или чипа (`press`), нет — сочетание или ⌥Tab (`shortcut`).
    /// `pc` — ПК из строки вкладки «ПК» (свой адрес); nil — основной ПК (`monitor.target`): ⌃⌥⌘W, ⌥Tab, его строка.
    ///
    /// Moonlight уже открыт:
    /// - стрим с этим пресетом открыла Mac Utils, или это `shortcut` — только вперёд;
    /// - Mac Utils открыла его с другим пресетом — перезапуск без вопроса (`open --args` запущенному не доходят);
    /// - открыт не Mac Utils (вручную, после перезапуска Mac Utils) — спросить в окне Mac Utils, молча не закрывать.
    @discardableResult
    package func open(_ preset: MoonlightPreset? = nil, source: OpenSource? = nil, pc: PCTarget? = nil) -> OpenResult {
        let source = source ?? (preset == nil ? .shortcut : .press)
        let preset = preset ?? monitor.selectedPreset
        let pc = pc ?? monitor.target
        if let builtin = usesBuiltin { return openBuiltin(builtin, preset: preset, source: source, pc: pc) }
        if relaunchTask != nil || isStarting {
            trace("Moonlight уже запускается — повтор пропускаю")  // l10n: data — строка журнала
            return .busy
        }
        let running = moonlight.isRunning
        let same = isActive(preset, pc: pc)
        if running, source == .shortcut || same {
            moonlight.activate()
            trace(same ? "«\(preset.name)» \(preset.width)×\(preset.height) · \(preset.fps) уже открыт — вывожу Moonlight вперёд"  // l10n: data — строка журнала
                                         : "Moonlight уже открыт — вывожу вперёд (сочетание или ⌥Tab, без перезапуска)")  // l10n: data — строка журнала
            log("Moonlight уже открыт — вывожу вперёд")
            return .broughtToFront
        }
        guard let command = command(for: preset, pc: pc) else { return failure(for: preset, pc: pc) }
        guard running else { return launchNow(command, preset: preset, pc: pc) }
        guard let active = activePreset else {
            // Открыт не Mac Utils: может идти стрим — не закрывать без спроса.
            let label = "\(preset.name) · \(preset.width)×\(preset.height) · \(preset.fps)"
            guard let ask else {
                moonlight.activate()
                trace("Moonlight открыт не Mac Utils, спросить негде — только вывожу вперёд")  // l10n: data — строка журнала
                return .broughtToFront
            }
            trace("Moonlight открыт не Mac Utils — спрашиваю, переподключить ли с «\(preset.name)»")  // l10n: data — строка журнала
            let detail = pc.map { !Self.sameHost($0.host, monitor.target?.host) } == true
                ? L("Переподключить к «%@» с пресетом «%@»? Текущий стрим закроется.", pc?.name ?? "", label)
                : L("Переподключить с пресетом «%@»? Текущий стрим закроется.", label)
            ask(ReconnectQuestion(title: L("Moonlight уже открыт"), detail: detail,
                                  reconnect: { [weak self] in self?.confirmReconnect(preset, pc: pc) },
                                  showOnly: { [weak self] in self?.showOnly() }))
            return .asked
        }
        trace("Moonlight открыт Mac Utils со стримом «\(active.name)» \(active.width)×\(active.height) — переподключаю с «\(preset.name)»: \(command.shown)")  // l10n: data — строка журнала
        startRelaunch(command, preset: preset, pc: pc)
        return .relaunched(command.line)
    }

    /// Стрим с этим пресетом этого ПК уже открыт Mac Utils.
    private func isActive(_ preset: MoonlightPreset, pc: PCTarget?) -> Bool {
        activePreset == preset && Self.sameHost(activeTarget?.host, pc?.host)
    }

    /// Один и тот же адрес ПК (нормализованно, `PCTarget.sameHost`); оба nil — тоже один.
    package nonisolated static func sameHost(_ a: String?, _ b: String?) -> Bool { PCTarget.sameHost(a, b) }

    /// Стрим открыт для основного ПК (`monitor.target`): плашка показывает его пинг и состояние, «ПК пропал» — о нём.
    package var activeIsMain: Bool { activeTarget == nil || Self.sameHost(activeTarget?.host, monitor.target?.host) }

    // MARK: - Встроенный стрим

    /// Стрим «Рабочего стола ПК» — встроенный: MU Stream запущена, им открыт текущий стрим, или (ничего не открыто
    /// Mac Utils) он выбран в настройках. Тогда «Отключиться» не идёт путём Moonlight.
    package var streamIsBuiltin: Bool {
        if builtin?.isRunning == true || activeVia == .builtin { return true }
        if activeVia == .moonlight { return false }
        return PCDesktopPrefs.opener(in: defaults) == .builtin && builtin?.isAvailable == true
    }

    /// Встроенный выбран в настройках и есть в сборке; иначе nil — открывает Moonlight, как раньше.
    package var usesBuiltin: BuiltinStreaming? {
        guard PCDesktopPrefs.opener(in: defaults) == .builtin, let builtin, builtin.isAvailable else { return nil }
        return builtin
    }

    /// Окно MU Stream вместо Moonlight. Идёт сеанс с этим пресетом (или сочетание, ⌥Tab) — только вперёд;
    /// другой пресет — переподключение в том же окне (MU Stream сама закрывает прежний сеанс).
    private func openBuiltin(_ builtin: BuiltinStreaming, preset: MoonlightPreset, source: OpenSource, pc: PCTarget?) -> OpenResult {
        if builtin.isActive, source == .shortcut || isActive(preset, pc: pc) {
            if builtin.isQueued {
                // Окна ещё нет — не молчать, сказать, чего ждём.
                notifyQueued()
                return .broughtToFront
            }
            builtin.show()
            trace("встроенный стрим уже открыт — вывожу вперёд")  // l10n: data — строка журнала
            return .broughtToFront
        }
        guard let host = pc?.host, !host.isEmpty else {
            trace("адрес ПК не задан")  // l10n: data — строка журнала
            notify?(L("Адрес ПК не задан"), L("Задайте его на странице «Windows-ПК»"))
            return .noAddress
        }
        // Те же пределы, что у Moonlight: негодный пресет не уходит в MU Stream.
        guard MoonlightCommand.openArguments(host: host, preset: preset) != nil else {
            trace("пресет «\(preset.name)» вне пределов — не запускаю")  // l10n: data — строка журнала
            notify?(L("Пресет «%@» не подходит", preset.name), L("Разрешение, к/с или битрейт вне пределов — исправьте его в «Рабочем столе ПК»"))
            return .badPreset
        }
        let options = PCDesktopPrefs.builtinOptions(in: defaults)
        guard builtin.connect(host: host, preset: preset, options: options) else {
            trace("MU Stream не запустилась")  // l10n: data — строка журнала
            notify?(L("Не удалось открыть встроенный стрим"), L("Откройте рабочий стол в Moonlight или переключите «Чем открывать»"))
            return .failed
        }
        activePreset = preset
        activeVia = .builtin
        activeTarget = pc
        if builtin.isQueued { notifyQueued() }
        let line = "MU Stream «\(preset.name)» \(preset.width)×\(preset.height) · \(preset.fps) · \(options.codec.rawValue)\(options.yuv444 ? " · 4:4:4" : "")"
        trace("запуск: \(line)")  // l10n: data — строка журнала
        log("рабочий стол ПК: \(line)")
        return .launched(line)
    }

    /// Для самопроверки: команда по нажатию, если Moonlight не запущен и если уже запущен. nil — нет адреса или пресет негодный.
    package func launchPreview(_ preset: MoonlightPreset) -> (notRunning: String, running: String)? {
        guard let base = monitor.connectArguments(preset) else { return nil }
        let line = MoonlightCommand.shellLine(DesktopLaunch.arguments(base))
        return (line, "открыт Mac Utils с «\(preset.name)» — только вперёд; с другим пресетом — закрыть (ждать ≤ \(Int(Self.relaunchTimeout)) с) → \(line); "  // l10n: data — строка журнала
                + "открыт не Mac Utils — спросить «Переподключить / Только показать»; ⌃⌥⌘W и ⌥Tab — только вперёд")  // l10n: data — строка журнала
    }

    /// Приложение «Desktop» среди приложений ПК в Moonlight; nil — Moonlight их ещё не получил.
    package var desktopAppKnown: Bool? { DesktopLaunch.hasApp(MoonlightCommand.app, in: DesktopLaunch.appNames(read: moonlightPrefs)) }

    /// Moonlight сейчас запущен (самопроверка — только чтение).
    package var moonlightRunning: Bool { moonlight.isRunning }

    /// «Переподключить» в вопросе: закрыть открытый Moonlight и открыть с пресетом (уже закрыт — просто открыть).
    package func confirmReconnect(_ preset: MoonlightPreset, pc: PCTarget? = nil) {
        guard relaunchTask == nil, !isStarting else { trace("«Переподключить»: запуск уже идёт"); return }  // l10n: data — строка журнала
        let pc = pc ?? monitor.target
        guard let command = command(for: preset, pc: pc) else { _ = failure(for: preset, pc: pc); return }
        guard moonlight.isRunning else { _ = launchNow(command, preset: preset, pc: pc); return }
        trace("«Переподключить»: закрываю открытый Moonlight и открываю «\(preset.name)»: \(command.shown)")  // l10n: data — строка журнала
        startRelaunch(command, preset: preset, pc: pc)
    }

    /// «Только показать» в вопросе.
    package func showOnly() {
        guard moonlight.isRunning else { return }
        moonlight.activate()
        trace("«Только показать»: Moonlight вперёд, стрим не трогаю")  // l10n: data — строка журнала
    }

    /// Вопрос «Moonlight уже открыт — переподключить?» с ответами для кнопок тоста.
    package struct ReconnectQuestion {
        package let title: String
        package let detail: String
        package let reconnect: @MainActor () -> Void
        package let showOnly: @MainActor () -> Void
    }

    /// Ушёл `open -n`, а Moonlight ещё не среди запущенных (и не вышло время).
    private var isStarting: Bool {
        guard let startedAt else { return false }
        if moonlight.isRunning || now().timeIntervalSince(startedAt) > Self.startingTimeout { self.startedAt = nil; return false }
        return true
    }

    private struct Command { let args: [String]; let line: String; let shown: String }

    private func command(for preset: MoonlightPreset, pc: PCTarget?) -> Command? {
        guard moonlight.isInstalled, let host = pc?.host, let base = MoonlightCommand.openArguments(host: host, preset: preset) else { return nil }
        let args = DesktopLaunch.arguments(base)
        if DesktopLaunch.hasApp(MoonlightCommand.app, in: DesktopLaunch.appNames(read: moonlightPrefs)) == false {
            trace("в Moonlight нет приложения «\(MoonlightCommand.app)» у ПК — Moonlight скажет «Failed to find application»")  // l10n: data — строка журнала
        }
        return Command(args: args, line: MoonlightCommand.shellLine(args), shown: DesktopLaunch.redacted(args, host: host))
    }

    /// Почему команды нет: тост и строка журнала.
    private func failure(for preset: MoonlightPreset, pc: PCTarget?) -> OpenResult {
        if !moonlight.isInstalled {
            trace("Moonlight не установлен")  // l10n: data — строка журнала
            notify?(L("Moonlight не установлен"), L("Установите Moonlight и добавьте в него ПК")); return .notInstalled
        }
        if pc?.host.isEmpty != false {
            trace("адрес ПК не задан")  // l10n: data — строка журнала
            notify?(L("Адрес ПК не задан"), L("Задайте его на странице «Windows-ПК»")); return .noAddress
        }
        trace("пресет «\(preset.name)» вне пределов — не запускаю")  // l10n: data — строка журнала
        notify?(L("Пресет «%@» не подходит", preset.name), L("Разрешение, к/с или битрейт вне пределов — исправьте его в «Рабочем столе ПК»"))
        return .badPreset
    }

    private func startRelaunch(_ command: Command, preset: MoonlightPreset, pc: PCTarget?) {
        relaunchTask = Task { [weak self] in
            await self?.relaunch(command, preset: preset, pc: pc)
            self?.relaunchTask = nil
        }
    }

    /// Закрыть запущенный Moonlight, дождаться (≤ `relaunchTimeout`) и открыть с пресетом.
    private func relaunch(_ command: Command, preset: MoonlightPreset, pc: PCTarget?) async {
        activePreset = nil
        moonlight.terminate()
        for _ in 0..<Int(Self.relaunchTimeout / 0.25) where moonlight.isRunning { await sleep(0.25) }
        if moonlight.isRunning {
            trace("Moonlight не закрылся за \(Int(Self.relaunchTimeout)) с — открываю новый экземпляр (open -n)")  // l10n: data — строка журнала
            notify?(L("Moonlight не закрылся"), L("Открываю новый рядом с зависшим — старое окно Moonlight закройте сами"))
        }
        _ = launchNow(command, preset: preset, pc: pc)
    }

    private func launchNow(_ command: Command, preset: MoonlightPreset, pc: PCTarget?) -> OpenResult {
        guard moonlight.launch(command.args) else {
            trace("open не запустил Moonlight: \(command.shown)")  // l10n: data — строка журнала
            notify?(L("Не удалось открыть Moonlight"), nil); return .failed
        }
        // Пока новый Moonlight не появился среди запущенных, повторное нажатие второй не запустит.
        startedAt = now()
        activePreset = preset
        activeVia = .moonlight
        activeTarget = pc
        log("рабочий стол ПК: \(command.line)")
        trace("запуск «\(preset.name)»: \(command.shown)")  // l10n: data — строка журнала
        if let pc, !MoonlightPrefs.knows(pc.host, read: moonlightPrefs),
           noticedUnknown.insert(PCTarget.normalized(pc.host)).inserted {
            // Адреса нет среди хостов Moonlight: может быть записан там иначе — не утверждать, а подсказать. Раз на ПК.
            trace("адреса ПК нет среди хостов Moonlight — Moonlight может не подключиться")  // l10n: data — строка журнала
            notify?(L("ПК «%@» не найден в Moonlight", pc.name),
                    L("Если Moonlight не подключится, добавьте и свяжите ПК в нём или выберите «Встроенный» в «Чем открывать»"))
        }
        if let screen = targetScreen {
            let mode = preset.displayMode ?? defaultMode
            Task { await self.placeWhenReady(on: screen, mode: mode) }
        }
        return .launched(command.line)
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
                notify?(L("ПК может быть не заблокирован"), why)
            case .unavailable?, nil:
                log("блокировать нечем")
                notify?(L("ПК может быть не заблокирован"), L("Нет связи с %@, а Win+L в стрим недоступен", PCAppName.current))
            }
        }
        closeStream()
        return lock
    }

    /// MU Link: `lock` и `ack` за 3 с. Нет связи или не подтвердил — Win+L в стрим (без подтверждения).
    package func lockWindows() async -> PCLockResult {
        let noLink = L("Нет связи с %@", PCAppName.current)
        var why = noLink
        // Блокируется ПК стрима (строка другого ПК — он, а не основной).
        if let locker, let host = activeTarget?.host ?? monitor.target?.host, let result = await locker.lockWithAck(host: host) {
            if result == .confirmed { return .confirmed }
            if case .unconfirmed(let text) = result { why = text }
        }
        if streamIsBuiltin {
            // Встроенный: Win+L уходит в сеанс MU Stream; Moonlight не трогаем.
            if let builtin, builtin.sendWinL() {
                await sleep(0.6)
                // MU Stream не подтверждает: сеанс мог закончиться, пока команда шла.
                return .unconfirmed(L("%@ — Win+L передан в MU Stream, но дошёл ли он до ПК, неизвестно", why))
            }
            return why == noLink ? .unavailable : .unconfirmed(why)
        }
        if keySender != nil, moonlight.isRunning {
            // Win+L уходит только в окно Moonlight впереди (кнопка во вкладке «ПК» или сочетание — Moonlight мог быть сзади).
            moonlight.activate()
            await sleep(0.4)
        }
        if let keySender, keySender.sendWinL() {
            // Дать Win+L дойти до ПК до закрытия стрима.
            await sleep(0.6)
            return .unconfirmed(L("%@ — отправлено Win+L в стрим, подтверждения нет", why))
        }
        return why == noLink ? .unavailable : .unconfirmed(why)
    }

    /// `Moonlight quit "<хост>"`, затем — если Moonlight не закрылся сам — закрыть. Встроенный — закрыть его сеанс.
    private func notifyQueued() {
        trace("MU Stream закрывает прежний сеанс — подключение после")  // l10n: data — строка журнала
        notify?(L("MU Stream закрывает прежний сеанс"), L("Подключение начнётся, как только он закроется — это до нескольких секунд"))
    }

    package func closeStream() {
        if streamIsBuiltin {
            // Встроенный выбран или открыт: только его `disconnect`. Moonlight (может, открытый вручную для другого ПК)
            // и программу на ПК не трогаем, даже если сеанс MU Stream уже кончился.
            if let builtin, builtin.isRunning {
                builtin.disconnect()
                log("встроенный стрим: отключиться")
            }
            return
        }
        // `quit` — тому ПК, чей стрим открыт (строка другого ПК), иначе основному.
        if let host = activeTarget?.host ?? monitor.target?.host, let args = MoonlightCommand.quitArguments(host: host) {
            moonlight.quit(args)
            log("Moonlight \(MoonlightCommand.shellLine(args).dropFirst(5))")
        }
        Task {
            await sleep(Self.quitGrace)
            if moonlight.isRunning { moonlight.terminate(); log("Moonlight закрыт") }
        }
    }

    /// Встроенный стрим закончился (окно закрыто или MU Stream вышла).
    package func builtinEnded() {
        guard builtin?.isActive != true else { return }
        activePreset = nil
    }

    /// Moonlight закрыли (сам человек или `quit`) — стрима «Рабочего стола ПК» больше нет.
    package func moonlightClosed() {
        guard !moonlight.isRunning else { return }
        activePreset = nil
    }

    /// Строка другого ПК (не основного) поменялась: на связи ли он (точка на плашке) и пропал ли (MU Link молчит дольше
    /// `otherGoneAfter`) — тогда зависший стрим Moonlight закрыть, как у основного. Не ПК стрима — ничего.
    /// MU Link замолчал ещё до начала стрима — стрим, значит, идёт без него (Sunshine жив): не зависший, не закрываем.
    /// Кадров Moonlight наружу не отдаёт, поэтому «картинка идёт» видна только так.
    package func noteOtherPC(host: String, reachable: Bool, offlineSince: Date?) {
        guard let active = activeTarget, !activeIsMain, Self.sameHost(active.host, host) else { return }
        if otherReachable != reachable { otherReachable = reachable }
        guard !reachable, let offlineSince, now().timeIntervalSince(offlineSince) >= Self.otherGoneAfter else { return }
        guard let activeSince, offlineSince > activeSince else {
            if !silentLinkLogged {
                silentLinkLogged = true
                trace("ПК стрима молчит по MU Link с начала стрима — стрим идёт без него, не закрываю")  // l10n: data — строка журнала
            }
            return
        }
        closeHung(reason: "ПК стрима пропал — закрываю зависший стрим")  // l10n: data — строка журнала
    }

    /// Сколько ПК из строки молчит, прежде чем его стрим считается зависшим (основной ПК решает монитор).
    package static let otherGoneAfter: TimeInterval = 60

    /// ПК пропал — зависшее окно Moonlight закрыть (настройка «Закрывать зависший стрим»).
    /// Закрывается только стрим, открытый «Рабочим столом ПК» (`activePreset`): Moonlight со списком хостов или стрим
    /// другого ПК не трогаем.
    package func pcGone() {
        // Встроенный сам показывает «ПК пропал»; Moonlight, открытый не нами, не трогаем.
        // Пропал основной ПК (его следит монитор): стрим другого ПК из строки вкладки «ПК» не трогаем.
        guard activeIsMain else { return }
        closeHung(reason: "ПК пропал — закрываю зависший стрим")  // l10n: data — строка журнала
    }

    /// Закрывается только стрим Moonlight, открытый «Рабочим столом ПК»; встроенный сам показывает «ПК пропал».
    private func closeHung(reason: String) {
        guard PCDesktopPrefs.bool(PCDesktopPrefs.closeHung, in: defaults), moonlight.isRunning, activePreset != nil, activeVia == .moonlight
        else { return }
        log(reason)
        moonlight.terminate()
        activePreset = nil
    }
}
