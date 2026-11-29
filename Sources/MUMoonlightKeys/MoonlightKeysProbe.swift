import AppKit
import MUCore
import MUDesign
import SwiftUI

/// Ключи прототипа (`open -n … --args --moonlight-keys-probe [--moonlight-keys-tap=session|hid] [--moonlight-keys-cmd=hide|pass]
/// [--moonlight-keys-post=pid|hid|session] [--moonlight-keys-shot=pass|capture] [--moonlight-keys-ctrl=flags|press]`).
/// Без `--moonlight-keys-probe` — nil.
package struct MoonlightProbeOptions: Equatable, Sendable {
    package static let flag = "--moonlight-keys-probe"

    // Умолчания — под полноэкранный стрим с «захватом системных сочетаний» (28.11, `.audit/moonlight.md`):
    // HID — раньше любого tap сеанса (и tap Moonlight, созданного позже нашего); свои события — тоже через HID, тем же
    // путём, что с клавиатуры; Ctrl — настоящим нажатием (SDL берёт модификаторы из flagsChanged, а не из флагов клавиши).
    package var level: MoonlightKeysTap.Level = .hid
    package var commandMode: MoonlightKeysMachine.CommandMode = .hide
    package var route: MoonlightPostRoute = .hid
    /// Горячие клавиши Mac Utils (скриншот): оставить системной горячей клавише или ловить tap и вызывать самим.
    /// По умолчанию — ловить (тест 321925a: при захвате системных сочетаний горячие клавиши Mac Utils сами не срабатывают).
    package var shot: ReservedHandling = .capture
    /// Ctrl замены: флагом в событии или настоящим нажатием (ревью #227, п. 2).
    package var control: MoonlightKeysMachine.ControlMode = .press

    package init() {}

    package static func parse(_ arguments: [String]) -> MoonlightProbeOptions? {
        guard arguments.contains(flag) else { return nil }
        var options = MoonlightProbeOptions()
        for argument in arguments {
            let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "--moonlight-keys-tap": options.level = MoonlightKeysTap.Level(rawValue: parts[1]) ?? options.level
            case "--moonlight-keys-cmd": options.commandMode = MoonlightKeysMachine.CommandMode(rawValue: parts[1]) ?? options.commandMode
            case "--moonlight-keys-post": options.route = MoonlightPostRoute(rawValue: parts[1]) ?? options.route
            case "--moonlight-keys-shot": options.shot = ReservedHandling(rawValue: parts[1]) ?? options.shot
            case "--moonlight-keys-ctrl": options.control = MoonlightKeysMachine.ControlMode(rawValue: parts[1]) ?? options.control
            default: continue
            }
        }
        return options
    }

    /// Писать ли событие в журнал: только с ⌘/⌥/⌃, смена модификаторов и всё, что заменено или поглощено. Простые
    /// буквы (и с одним ⇧) — никогда: иначе в журнал попадает набранный текст, например пароль (ревью #227, п. 1).
    package static func shouldLog(_ stroke: KeyStroke, action: MoonlightKeyAction?) -> Bool {
        if stroke.kind == .flags { return true }
        if let action, action != .pass { return true }
        return KeyFlags.has(stroke.flags, KeyFlags.command) || KeyFlags.has(stroke.flags, KeyFlags.option)
            || KeyFlags.has(stroke.flags, KeyFlags.control)
    }

    /// Строка журнала для события, пока впереди Moonlight (только коды).
    package static func line(tap: String, stroke: KeyStroke, action: MoonlightKeyAction?, window: String) -> String {
        let result: String
        switch action {
        case .none: result = "наблюдатель"
        case .pass?: result = "как есть"
        case let .modify(out)?: result = "заменено → \(out)"
        case let .replace(list)?: result = list.isEmpty ? "поглощено" : "вместо него: " + list.map(\.description).joined(separator: ", ")
        case let .hotKey(id)?: result = "горячая клавиша Mac Utils \(id) — поймана tap, вызываю сам"
        case let .mac(action)?: result = "переключатель программ Mac\(action.reverse ? " (обратно)" : "") — поймано tap, на ПК ничего"
        }
        return "клавиши Moonlight: tap \(tap) увидел \(stroke) — \(result); окно \(window)"
    }
}

/// Прототип (MOON-2, риск №1 ТЗ): увидит ли наш tap ⌘-сочетания раньше Moonlight в окне и на весь экран с «захватом
/// системных сочетаний». Замена — на выбранном уровне (session или HID), на другом — наблюдатель только для журнала.
/// HUD с кнопками «Win+L в стрим» (через 5 с, разными путями). В журнал — только коды клавиш.
@MainActor
package final class MoonlightKeysProbe {
    package static var current: MoonlightKeysProbe?
    /// Текущие горячие клавиши Mac Utils (скриншот и др.) — даёт приложение (значения из настроек, могли быть переназначены).
    package static var reservedKeys: () -> [MoonlightReservedKey] = { [] }
    /// Выполнить действие горячей клавиши Mac Utils (режим `--moonlight-keys-shot=capture`) — даёт приложение.
    package static var runHotKey: (UInt32) -> Void = { _ in }
    /// ⌘Tab при Moonlight впереди — переключатель программ Mac; даёт приложение.
    package static var runMac: (MoonlightMacAction) -> Void = { _ in }
    /// Переключатель программ Mac открыт — клавиши ему как есть; даёт приложение.
    package static var bypass: () -> Bool = { false }

    private let options: MoonlightProbeOptions
    private let tap: MoonlightKeysTap
    /// Горячие клавиши Mac Utils и ⌘Tab на уровне сеанса (их туда вбрасывает Logi) — когда замена на HID.
    private var sessionTap: MoonlightKeysTap?
    private var witness: EventTap?
    private let model = MoonlightProbeModel()
    private var panel: NSPanel?
    private var timer: Timer?
    /// Режим окна Moonlight и окна pid — раз в 0,5 с, а не на каждое нажатие (список окон дорогой).
    private var windowText = "окна нет"

    package static func startIfRequested(arguments: [String] = CommandLine.arguments) -> MoonlightKeysProbe? {
        guard !AppEnvironment.isRunningTests, let options = MoonlightProbeOptions.parse(arguments) else { return nil }
        let probe = MoonlightKeysProbe(options: options)
        probe.start()
        current = probe
        return probe
    }

    init(options: MoonlightProbeOptions, defaults: UserDefaults = .standard) {
        self.options = options
        // Выключатели страницы «Клавиатура» и ⌘Q — как у сервиса (раньше прототип их не читал: выключенная ⌘R → Ctrl+R
        // всё равно уходила в стрим, проверка 3576127).
        var machine = MoonlightKeysMachine(enabled: Self.enabled(overrides: MoonlightKeysService.savedOverrides(defaults)),
                                           commandMode: options.commandMode)
        machine.quitSendsAltF4 = MoonlightKeysService.savedQuitSendsAltF4(defaults)
        machine.reservedHandling = options.shot
        machine.controlMode = options.control
        tap = MoonlightKeysTap(level: options.level, route: options.route, machine: machine)
    }

    /// Замены прототипа: как на странице «Клавиатура»; ⇧⌘4 → Win+Shift+S включено, если его там не трогали
    /// (проверить, кто сработает первым; в функции по умолчанию выключено).
    package static func enabled(overrides: [String: Bool]) -> Set<String> {
        var overrides = overrides
        if overrides["snip"] == nil { overrides["snip"] = true }
        return MoonlightShortcut.enabled(overrides: overrides)
    }

    /// Замены, которые сейчас действуют в прототипе, и ⌘Q (для журнала и тестов).
    package var enabledShortcuts: Set<String> { tap.machine.enabled }
    package var quitSendsAltF4: Bool { tap.machine.quitSendsAltF4 }

    /// Выключатель на странице «Клавиатура» переключили, пока идёт прототип.
    package func apply(overrides: [String: Bool], quitSendsAltF4: Bool) {
        let enabled = Self.enabled(overrides: overrides)
        for tap in [tap, sessionTap].compactMap({ $0 }) {
            tap.machine.enabled = enabled
            tap.machine.quitSendsAltF4 = quitSendsAltF4
        }
        log("клавиши Moonlight, прототип: настройки страницы — \(Self.settingsText(enabled: enabled, quitSendsAltF4: quitSendsAltF4))")
    }

    /// «выключено: reload, snip; ⌘Q — Alt+F4» — что из таблицы не действует.
    package static func settingsText(enabled: Set<String>, quitSendsAltF4: Bool) -> String {
        let off = MoonlightShortcut.all.map(\.id).filter { !enabled.contains($0) }
        return "выключено: \(off.isEmpty ? "ничего" : off.joined(separator: ", ")); ⌘Q — \(quitSendsAltF4 ? "Alt+F4" : "ничего")"
    }

    private func log(_ text: String) {
        Log.moonlight.info("\(text, privacy: .public)")
        model.last = text
    }

    private func start() {
        let capture = MoonlightSystem.capturesSystemKeys().map { $0 ? "1" : "0" } ?? "не задан"
        log("клавиши Moonlight, прототип: замена на уровне \(options.level.rawValue), ⌘ \(options.commandMode.rawValue), Ctrl \(options.control.rawValue), свои события \(options.route.rawValue); capturesyskeys=\(capture); доступ к Accessibility: \(Permissions.accessibility ? "да" : "НЕТ")")
        log("клавиши Moonlight, прототип: настройки страницы — \(Self.settingsText(enabled: tap.machine.enabled, quitSendsAltF4: tap.machine.quitSendsAltF4))")
        tap.onEvent = { [weak self] stroke, action in
            guard let self, MoonlightSystem.frontPID != nil, MoonlightProbeOptions.shouldLog(stroke, action: action) else { return }
            self.log(MoonlightProbeOptions.line(tap: self.options.level.rawValue, stroke: stroke, action: action, window: self.windowText))
        }
        tap.reservedKeys = { MoonlightKeysProbe.reservedKeys() }
        tap.onHotKey = { [weak self] id in
            self?.log("клавиши Moonlight: горячая клавиша Mac Utils \(id) поймана tap — вызываю действие")
            MoonlightKeysProbe.runHotKey(id)
        }
        tap.onMac = { [weak self] action in
            self?.log("клавиши Moonlight: ⌘Tab пойман tap — переключатель программ Mac\(action.reverse ? " (обратно)" : "")")
            MoonlightKeysProbe.runMac(action)
        }
        tap.bypass = { MoonlightKeysProbe.bypass() }
        tap.onLoop = { [weak self] in self?.log("клавиши Moonlight: петля своих событий — перехват снят") }
        let reserved = MoonlightKeysProbe.reservedKeys().map { "\($0.id): код \($0.keyCode) \(KeyStroke.modifierText($0.mods.flags))" }
        log("клавиши Moonlight: горячие клавиши Mac Utils вне замен (\(options.shot.rawValue)): \(reserved.isEmpty ? "—" : reserved.joined(separator: "; "))")
        let started = tap.start()
        log("клавиши Moonlight: tap \(options.level.rawValue) (замена) \(started ? "запущен" : "НЕ запущен")")
        if let sessionTap = MoonlightKeysTap.sessionHotKeys(for: tap) {
            sessionTap.onEvent = { [weak self] stroke, action in
                guard let self, action != .pass else { return }
                self.log(MoonlightProbeOptions.line(tap: "session (горячие клавиши)", stroke: stroke, action: action, window: self.windowText))
            }
            log("клавиши Moonlight: tap session (горячие клавиши Mac Utils, ⌘Tab) \(sessionTap.start() ? "запущен" : "НЕ запущен")")
            self.sessionTap = sessionTap
        }
        // Наблюдатель на другом уровне: видит ли событие тот уровень, где замены нет.
        let other: MoonlightKeysTap.Level = options.level == .hid ? .session : .hid
        let witness = EventTap(types: [.keyDown, .keyUp, .flagsChanged], listenOnly: true,
                               location: other == .hid ? .cghidEventTap : .cgSessionEventTap) { [weak self] type, event in
            guard let self, MoonlightSystem.frontPID != nil,
                  !MoonlightKeys.isOwn(userData: event.getIntegerValueField(.eventSourceUserData),
                                       sourcePID: event.getIntegerValueField(.eventSourceUnixProcessID)) else { return true }
            let kind: KeyStroke.Kind = type == .keyDown ? .down : type == .keyUp ? .up : .flags
            let stroke = KeyStroke(kind, event.getIntegerValueField(.keyboardEventKeycode), event.flags.rawValue)
            if MoonlightProbeOptions.shouldLog(stroke, action: nil) {
                self.log(MoonlightProbeOptions.line(tap: other.rawValue, stroke: stroke, action: nil, window: self.windowText))
            }
            return true
        }
        log("клавиши Moonlight: tap \(other.rawValue) (наблюдатель) \(witness.start() ? "запущен" : "НЕ запущен")")
        self.witness = witness
        showPanel()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func refresh() {
        let state = MoonlightFrontDetector.shared.state
        // Окно того процесса, что впереди; при двух процессах Moonlight — не фонового (ревью #231, п. 6).
        if let pid = state.pid ?? MoonlightSystem.running?.processIdentifier {
            let info = MoonlightSystem.windowInfo(pid: pid, frontmost: state.pid != nil)
            windowText = "\(info.mode.title) (\(info.summary))"
        } else {
            windowText = "Moonlight не запущен"
        }
        model.status = "Moonlight: \(state.title), окно \(windowText)"
        model.setup = "Замена: \(options.level.rawValue) · ⌘: \(options.commandMode.rawValue) · Ctrl: \(options.control.rawValue) · свои события: \(options.route.rawValue) · скриншот: \(options.shot.rawValue)"
    }

    /// Горячая клавиша Mac Utils сработала (из приложения): видно, срабатывает ли она поверх Moonlight.
    package func noteHotKey(_ id: UInt32) {
        log("клавиши Moonlight: горячая клавиша Mac Utils \(id) сработала; Moonlight \(MoonlightFrontDetector.shared.state.title), окно \(windowText)")
    }

    /// «Win+L в стрим»: отсчёт 5 с (вернуться в окно Moonlight) и отправка, только если Moonlight впереди
    /// (28.11 кнопки слали, пока впереди был не Moonlight).
    fileprivate func sendWinL(route: MoonlightPostRoute) {
        log("клавиши Moonlight: Win+L (\(route.rawValue)) через 5 с — вернитесь в окно Moonlight")
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                MoonlightFrontDetector.shared.refresh()
                guard let pid = MoonlightSystem.frontPID else {
                    self.log("клавиши Moonlight: Win+L (\(route.rawValue)) не отправлено: Moonlight не впереди (\(MoonlightFrontDetector.shared.state.title))")
                    return
                }
                MoonlightSystem.post(MoonlightShortcut.winL, route: route, pid: pid)
                self.log("клавиши Moonlight: Win+L отправлено (\(route.rawValue)): \(MoonlightShortcut.winL.map(\.description).joined(separator: ", ")); Moonlight впереди, окно \(self.windowText)")
            }
        }
    }

    private func showPanel() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 220), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: MoonlightProbeView(model: model) { [weak self] route in self?.sendWinL(route: route) })
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - panel.frame.width - 16, y: screen.maxY - panel.frame.height - 16))
        }
        panel.orderFrontRegardlessOnScreen("Прототип клавиш Moonlight")
        self.panel = panel
        refresh()
    }
}

@MainActor
private final class MoonlightProbeModel: ObservableObject {
    @Published var status = ""
    @Published var setup = ""
    @Published var last = ""
}

private struct MoonlightProbeView: View {
    @ObservedObject var model: MoonlightProbeModel
    let send: (MoonlightPostRoute) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text("Прототип клавиш Moonlight").font(DS.Font.bodyStrong).foregroundStyle(Color.dsText)
            Text(model.status).font(DS.Font.rowSub).foregroundStyle(Color.dsMute)
            Text(model.setup).font(DS.Font.rowSub).foregroundStyle(Color.dsMute)
            Text("Win+L в стрим через 5 с:").font(DS.Font.rowSub).foregroundStyle(Color.dsText)
            HStack(spacing: DS.Space.s) {
                ForEach(MoonlightPostRoute.allCases, id: \.self) { route in
                    Button(route == .pid ? "В процесс" : route == .hid ? "HID" : "Сеанс") { send(route) }
                        .buttonStyle(.graphite(.secondary, size: .compact))
                        .help("Win+L \(route.title)")
                }
            }
            Text(model.last).font(DS.Font.rowSub).foregroundStyle(Color.dsMute).lineLimit(3)
        }
        .frame(width: 340, alignment: .leading)
        .floating()
    }
}
