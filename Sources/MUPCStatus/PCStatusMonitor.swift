import Combine
import Foundation
import MUL10n

/// Какой ПК проверяем и откуда взят адрес.
package struct PCTarget: Equatable, Sendable {
    package enum Source: String, Sendable {
        case manual, moonlight, link
        package var text: String {
            switch self {
            case .manual: return L("задан вручную")
            case .moonlight: return L("из настроек Moonlight")
            case .link: return L("из связи MU Link")
            }
        }
    }
    package var host: String
    package var name: String
    package var source: Source

    package init(host: String, name: String, source: Source) { self.host = host; self.name = name; self.source = source }

    /// Адрес для сравнения: без порта и скобок IPv6, без точки в конце имени, без регистра.
    package static func normalized(_ host: String) -> String {
        var h = MoonlightPrefs.stripPort(host).lowercased()
        while h.hasSuffix(".") { h.removeLast() }
        return h
    }

    /// Один и тот же адрес ПК (нормализованно); оба nil — тоже один. Имя и IP одного ПК так не сравнить —
    /// для этого `MoonlightPrefs.aliases`.
    package static func sameHost(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return normalized(a) == normalized(b)
    }

    /// Адрес `host` — один из `candidates` (сам адрес и его псевдонимы).
    package static func matches(_ host: String?, any candidates: [String]) -> Bool {
        guard let host, !normalized(host).isEmpty else { return false }
        return candidates.contains { sameHost(host, $0) }
    }
}

/// Что известно от MU Link (связка — в приложении: `LinkClient` → сюда). Модуль от MU Link не зависит.
package struct PCLinkSnapshot: Equatable, Sendable {
    package var online = false
    package var pingMs: Int?
    /// Аптайм ПК, с.
    package var uptime: Int?
    /// «от сети», «от батареи 80 %»; nil — неизвестно.
    package var power: String?
    /// Адрес связанного ПК и его имя на этом Mac («Переименовать»); nil — не связан или имени нет.
    package var host: String?
    package var name: String?

    package init(online: Bool = false, pingMs: Int? = nil, uptime: Int? = nil, power: String? = nil, host: String? = nil, name: String? = nil) {
        self.online = online; self.pingMs = pingMs; self.uptime = uptime; self.power = power; self.host = host; self.name = name
    }
}

/// Ключи настроек функции (UserDefaults приложения).
package enum PCStatusPrefs {
    /// Значок ПК в строке меню (по умолчанию включён; виден, только если адрес ПК известен).
    package static let icon = "pcStatus.icon"
    /// Окна «ПК пропал», «Sunshine не отвечает», «снова в сети» (по умолчанию включены).
    package static let notify = "pcStatus.notify"
    /// Переподключать Moonlight самому, когда ПК вернулся (по умолчанию выключено).
    package static let autoConnect = "pcStatus.autoConnect"
    /// Адрес ПК вручную; пусто — из Moonlight или MU Link.
    package static let address = "pcStatus.address"
    /// Выбранный пресет (`MoonlightPreset.id`).
    package static let preset = "pcStatus.preset"
    /// «Свой» пресет, JSON.
    package static let customPreset = "pcStatus.customPreset"
    /// Имя ПК на этом Mac без MU Link («Переименовать»); пусто — `customname` Moonlight или «ПК».
    package static let name = "pcStatus.name"

    package static func bool(_ key: String, default value: Bool, in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? value
    }

    package static func custom(in defaults: UserDefaults = .standard) -> MoonlightPreset {
        guard let data = defaults.data(forKey: customPreset),
              var preset = try? JSONDecoder().decode(MoonlightPreset.self, from: data), preset.isValid else { return .customDefault }
        preset.id = MoonlightPreset.customID
        // Имя «Свой» в настройках не меняется — показываем на языке интерфейса, а не то, что записалось в JSON.
        preset.name = MoonlightPreset.customDefault.name
        return preset
    }

    package static func saveCustom(_ preset: MoonlightPreset, in defaults: UserDefaults = .standard) {
        var p = preset
        p.id = MoonlightPreset.customID
        if p.name.trimmingCharacters(in: .whitespaces).isEmpty { p.name = MoonlightPreset.customDefault.name }
        if let data = try? JSONEncoder().encode(p) { defaults.set(data, forKey: customPreset) }
    }
}

/// Статус ПК для строки меню: раз в 10 с TCP-проверка порта Moonlight; если молчит — состояние пира Tailscale
/// (только чтение). Плюс MU Link от приложения. Переходы — `PCStatusMachine`, события — в `onEvent`.
@MainActor
package final class PCStatusMonitor: ObservableObject {
    package nonisolated static let interval: TimeInterval = 10
    package nonisolated static let probeTimeout: TimeInterval = 3

    @Published package private(set) var state: PCState = .noAddress
    @Published package private(set) var target: PCTarget?
    /// С какого момента текущее состояние.
    @Published package private(set) var since: Date?
    @Published package private(set) var lastHeard: Date?
    /// Пинг MU Link, иначе время TCP-подключения к порту Moonlight.
    @Published package private(set) var pingMs: Int?
    @Published package private(set) var link = PCLinkSnapshot()
    /// Последняя проверка (для журнала и самопроверки).
    @Published package private(set) var lastProbe: PCProbe?

    package var onEvent: ((PCEvent, PCTarget) -> Void)?

    private let probe: PCPortProbing
    private let tailscale: TailscaleReading
    private let network: MacNetworkMonitor?
    private let interval: TimeInterval
    private let moonlight: MoonlightPrefs.Reader
    private let defaults: UserDefaults
    private let now: () -> Date
    private let log: (String) -> Void
    private var machine: PCStatusMachine
    private var loop: Task<Void, Never>?
    /// `start()` вызван (а `stop()` — нет): после сна проверки возобновляются.
    private var wanted = false
    private var checking = false
    private var again = false
    private var tcpMs: Int?

    package init(probe: PCPortProbing = TCPPortProbe(), tailscale: TailscaleReading = TailscaleCLI(),
                 network: MacNetworkMonitor? = MacNetworkMonitor(), interval: TimeInterval = PCStatusMonitor.interval,
                 moonlight: @escaping MoonlightPrefs.Reader = MoonlightPrefs.system, defaults: UserDefaults = .standard,
                 now: @escaping () -> Date = Date.init, log: @escaping (String) -> Void = { _ in }) {
        self.probe = probe; self.tailscale = tailscale; self.network = network; self.interval = interval
        self.moonlight = moonlight; self.defaults = defaults; self.now = now; self.log = log
        machine = PCStatusMachine(now: now())
        target = resolveTarget()
        state = target == nil ? .noAddress : .checking
    }

    package var isRunning: Bool { loop != nil }
    package var isStarted: Bool { wanted }

    /// Начать проверки (раз в `interval`, первая — сразу).
    package func start() {
        guard !wanted else { return }
        wanted = true
        // Смена сети во сне и в тёмном пробуждении (цикл на паузе) — без проверки: лишний запуск `tailscale status` ни к чему.
        network?.onChange = { [weak self] _ in Task { @MainActor in if self?.isRunning == true { self?.checkNow() } } }
        network?.start()
        startLoop()
    }

    package func stop() {
        wanted = false
        loop?.cancel(); loop = nil
        network?.stop()
        network?.onChange = nil
    }

    private func startLoop() {
        guard loop == nil else { return }
        let interval = interval
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    /// Mac засыпает (`willSleep`): проверки на паузу — проверка в момент сна или в тёмном пробуждении не нужна.
    package func sleep() {
        loop?.cancel(); loop = nil
    }

    /// Mac проснулся (`didWake`): сначала проверка, время сна — не тишина ПК; проверки — снова по расписанию.
    package func wake() {
        machine.wake(now: now())
        publish()
        if wanted, loop == nil { startLoop() } else { checkNow() }
    }

    /// Проверить сейчас (вне расписания).
    package func checkNow() {
        Task { await check() }
    }

    /// Новые сведения от MU Link. Связь появилась или пропала — проверить сразу.
    package func noteLink(_ snapshot: PCLinkSnapshot) {
        let old = link
        link = snapshot
        if state == .online || state == .sunshineDown { pingMs = targetLink.pingMs ?? tcpMs }
        noteLinkMatch()
        if old.online != snapshot.online || old.host != snapshot.host || old.name != snapshot.name {
            if old.host != snapshot.host || old.name != snapshot.name { retarget() }
            checkNow()
        }
    }

    /// Адрес в настройках сменился.
    package func settingsChanged() {
        retarget()
        checkNow()
    }

    /// Адрес: вручную → Moonlight → MU Link. Имя: MU Link («Переименовать» там) → своё («Переименовать» здесь,
    /// без MU Link) → `customname` Moonlight → «ПК». Имя, пинг, аптайм и ДБЖ от MU Link — только если MU Link говорит
    /// о ПК с этим же адресом (`linkMatches`): иначе это другой ПК, и его сведения к этому адресу не примешиваются.
    package func resolveTarget() -> PCTarget? {
        let manual = (defaults.string(forKey: PCStatusPrefs.address) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let moon = MoonlightPrefs.defaultHost(read: moonlight)
        let own = (defaults.string(forKey: PCStatusPrefs.name) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let found: (host: String, source: PCTarget.Source)
        if !manual.isEmpty { found = (MoonlightPrefs.stripPort(manual), .manual) }
        else if let moon { found = (moon.address, .moonlight) }
        else if let host = link.host, !host.isEmpty { found = (host, .link) }
        else { return nil }
        let linkName = linkMatches(found.host) ? link.name : nil
        // Имя Moonlight — только у того хоста, чей адрес и проверяем.
        let moonName = moon.flatMap { PCTarget.sameHost($0.address, found.host) ? $0.name : nil }
        let name = linkName ?? (own.isEmpty ? nil : String(own.prefix(60))) ?? moonName ?? L("ПК")
        return PCTarget(host: found.host, name: name, source: found.source)
    }

    /// MU Link говорит о ПК с этим адресом: адрес пары — он сам или другой адрес того же хоста Moonlight (имя ↔ IP).
    package func linkMatches(_ host: String) -> Bool {
        guard let linkHost = link.host, !linkHost.isEmpty else { return false }
        return PCTarget.matches(linkHost, any: MoonlightPrefs.aliases(of: host, read: moonlight))
    }

    /// Адрес и другие адреса того же ПК в Moonlight — тем же чтением настроек, что у монитора (под тестами — ничем).
    package func aliases(of host: String) -> [String] { MoonlightPrefs.aliases(of: host, read: moonlight) }

    /// Последнее, что сказали в журнал о совпадении MU Link с адресом (nil — ещё ничего).
    private var linkIgnoredLogged: Bool?

    /// MU Link есть, а говорит о другом адресе — в журнал, без адресов: «почему пропали аптайм и ДБЖ» видно. Раз на смену.
    private func noteLinkMatch() {
        guard let target, let host = link.host, !host.isEmpty else { return }
        let ignored = !linkMatches(target.host)
        guard ignored != linkIgnoredLogged else { return }
        linkIgnoredLogged = ignored
        log(ignored ? "монитор ПК: MU Link о другом адресе — его сведения (имя, пинг, аптайм, ДБЖ) не учитываются"  // l10n: data — строка журнала
                    : "монитор ПК: MU Link о том же ПК — сведения учитываются")  // l10n: data — строка журнала
    }

    /// Сведения MU Link о проверяемом ПК; MU Link о другом ПК (или его нет) — пусто.
    package var targetLink: PCLinkSnapshot {
        guard let target, linkMatches(target.host) else { return PCLinkSnapshot() }
        return link
    }

    private func retarget() {
        let next = resolveTarget()
        guard next != target else { return }
        if next?.host != target?.host {
            machine = PCStatusMachine(now: now())
            tcpMs = nil
        }
        target = next
        publish()
        noteLinkMatch()
    }

    /// Одна проверка; параллельные вызовы складываются в одну следующую.
    package func check() async {
        if checking { again = true; return }
        checking = true
        defer { checking = false }
        repeat {
            again = false
            await checkOnce()
        } while again
    }

    private func checkOnce() async {
        retarget()
        guard let target else {
            state = .noAddress; since = nil; pingMs = nil; lastProbe = nil
            return
        }
        var p = PCProbe(macOnline: network?.isOnline ?? true, sunshine: false, tailscale: nil, link: targetLink.online)
        if p.macOnline {
            let ms = await probe.probe(host: target.host, port: PCPorts.moonlight, timeout: Self.probeTimeout)
            tcpMs = ms
            p.sunshine = ms != nil
            // Tailscale спрашиваем, только когда порт молчит: отличить «Sunshine не отвечает» от «пропал».
            if ms == nil, let report = await tailscale.status(address: target.host) {
                p.tailscale = report.peerOnline
                // Wi-Fi есть, а интернета нет: сам Mac не в сети Tailscale — про ПК сказать нечего.
                if report.selfOnline == false, report.running { p.macOnline = false }
                // Tailscale на Mac выключен, а ПК — по адресу Tailscale: ПК не виноват.
                if !report.running, !TailscaleStatus.isLocalAddress(target.host) { p.macTailscaleOff = true }
            }
        }
        // Пока шла проверка, адрес могли сменить — результат не про тот ПК.
        guard target == self.target else { return }
        p.link = targetLink.online
        lastProbe = p
        let before = machine.state
        let events = machine.update(p, now: now())
        publish()
        if before != machine.state { log("ПК: \(Self.describe(machine.state)) (порт \(p.sunshine ? "отвечает" : "молчит"), Tailscale \(p.tailscale.map { $0 ? "в сети" : "не в сети" } ?? "—"), MU Link \(p.link ? "на связи" : "—"))") }
        for event in events { onEvent?(event, target) }
    }

    private func publish() {
        if target == nil { state = .noAddress; since = nil; return }
        state = machine.state
        // «В сети N» — только когда начало видели: после пробуждения Mac это было бы «меньше минуты» при ПК, работающем часами.
        since = machine.state == .online && !machine.sawComingOnline ? nil : machine.since
        lastHeard = machine.lastHeard
        pingMs = state == .online || state == .sunshineDown ? (targetLink.pingMs ?? tcpMs) : nil
    }

    // MARK: - Тексты

    package nonisolated static func describe(_ state: PCState) -> String {
        switch state {
        case .noAddress: return L("адреса ПК нет")
        case .checking: return L("проверяю")
        case .online: return L("в сети")
        case .sunshineDown: return L("Sunshine не отвечает")
        case .gone: return L("пропал — похоже, нет света")
        case .macOffline: return L("нет интернета на Mac")
        case .tailscaleOff: return L("Tailscale на Mac выключен")
        }
    }

    /// Короткая метка для значка состояния.
    package var pillText: String {
        switch state {
        case .noAddress: return L("Нет адреса")
        case .checking: return L("Проверяю")
        case .online: return L("В сети")
        case .sunshineDown: return L("Sunshine молчит")
        case .gone: return L("Пропал")
        case .macOffline: return L("Нет интернета")
        case .tailscaleOff: return L("Tailscale выкл.")
        }
    }

    /// Заголовок строки: «В сети 3 ч 12 мин», «Нет 25 мин — похоже, нет света».
    package var headline: String {
        let t = now()
        switch state {
        case .noAddress: return L("Адрес ПК не задан")
        case .checking: return L("Проверяю связь с ПК…")
        case .online: return since.map { L("В сети %@", pcDuration(t.timeIntervalSince($0))) } ?? L("В сети")
        case .sunshineDown: return L("Sunshine на ПК не отвечает")
        case .gone: return since.map { L("Нет %@ — похоже, нет света", pcDuration(t.timeIntervalSince($0))) } ?? L("Пропал — похоже, нет света")
        case .macOffline: return L("Нет интернета на Mac")
        case .tailscaleOff: return L("Tailscale на Mac выключен")
        }
    }

    /// Подпись: «пинг 18 мс · ДБЖ: от сети», «ПК в сети, но Moonlight подключиться не сможет».
    package var detail: String {
        switch state {
        case .online:
            var parts: [String] = []
            if let pingMs { parts.append(L("пинг %lld мс", pingMs)) }
            let link = targetLink
            if link.online, let uptime = link.uptime { parts.append(L("работает %@", pcDuration(TimeInterval(uptime)))) }
            if link.online, let power = link.power { parts.append(L("ДБЖ: %@", power)) }
            return parts.isEmpty ? L("Moonlight может подключиться") : parts.joined(separator: " · ")
        case .sunshineDown: return L("ПК в сети, но Moonlight подключиться не сможет")
        case .gone:
            let tailscale = lastProbe?.tailscale != nil
            guard let lastHeard else { return tailscale ? L("Молчат и ПК, и его Tailscale") : L("ПК не отвечает") }
            let at = Self.clock(lastHeard)
            return tailscale ? L("Молчат и ПК, и его Tailscale с %@", at) : L("ПК не отвечает с %@", at)
        case .macOffline: return L("Про ПК узнаем, когда сеть вернётся")
        case .tailscaleOff: return L("ПК доступен через Tailscale — включите его на Mac")
        case .checking: return target.map { L("%@, порт %@", $0.host, String(PCPorts.moonlight)) } ?? ""
        case .noAddress: return L("Добавьте ПК в Moonlight или задайте адрес в настройках «Windows-ПК»")
        }
    }

    package nonisolated static func clock(_ date: Date) -> String {
        let f = DateFormatter()
        if Calendar.current.isDateInToday(date) {
            f.locale = MUL10n.locale
            f.dateFormat = "HH:mm"
        } else {
            MUL10n.setDateFormat(f, russian: "d MMM HH:mm", template: "dMMMjmm")
        }
        return f.string(from: date)
    }

    // MARK: - Пресеты

    /// «Работа» (из Moonlight), «Слабый интернет», «Свой».
    package var presets: [MoonlightPreset] {
        if let presetSource { let list = presetSource(); if !list.isEmpty { return list } }
        return [MoonlightPreset.work(read: moonlight), .weak, PCStatusPrefs.custom(in: defaults)]
    }

    /// Пресеты от «Рабочего стола ПК» (MOON-6): разрешения виртуального экрана ПК, по монитору. nil — свои три.
    package var presetSource: (() -> [MoonlightPreset])? {
        didSet { objectWillChange.send() }
    }

    /// Пресеты изменились снаружи — перерисовать вкладку и настройки.
    package func presetsChanged() { objectWillChange.send() }

    package var selectedPreset: MoonlightPreset {
        let id = defaults.string(forKey: PCStatusPrefs.preset) ?? MoonlightPreset.workID
        return presets.first { $0.id == id } ?? presets[0]
    }

    package func select(_ preset: MoonlightPreset) {
        defaults.set(preset.id, forKey: PCStatusPrefs.preset)
        objectWillChange.send()
    }

    /// Аргументы `open` для «Подключить» с выбранным (или данным) пресетом; nil — нет адреса или он негодный.
    package func connectArguments(_ preset: MoonlightPreset? = nil) -> [String]? {
        guard let target else { return nil }
        return MoonlightCommand.openArguments(host: target.host, preset: preset ?? selectedPreset)
    }
}
