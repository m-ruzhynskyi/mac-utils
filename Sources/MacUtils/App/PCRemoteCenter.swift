import AppKit
import Carbon.HIToolbox
import Combine
import MUCore
import MUDesign
import MUFeatureCatalog
import MULink
import MUPCRemote
import MUPCStatus
import SystemConfiguration

/// Mac как пульт RDP (этап ③): несколько ПК, у каждого своя связь MU Link; «Подключиться» (.rdp в Windows App) по кнопке,
/// ⌃⌥⌘R и строке палитры ⌃⌥⌘K; состояние ПК для меню значка ПК — из `status` (§6.6) и проверки порта 3389.
///
/// Первый ПК — `LinkCenter.client` (прежний `mu-link.json`): буфер, файлы, ссылки и остальное работают с ним, как раньше.
/// Остальные — свои `LinkClient` (`mu-link-<id>.json`): состояние и «Подключиться».
@MainActor
enum PCRemoteCenter {
    static let model = PCRemoteModel()
    /// Проверка порта RDP — та же, что для Moonlight: только TCP-подключение. Тесты подменяют.
    static var probe: PCPortProbing = TCPPortProbe()
    static var launcher = RDPLauncher()
    static let rdpPort: UInt16 = 3389
    /// Как часто проверять порт 3389 (и сразу — при открытии меню ПК).
    static let probeInterval: TimeInterval = 30

    private static let store = LinkRosterStore.standard
    private static var roster = LinkRoster()
    private static var extra: [String: LinkClient] = [:]
    private static var subscriptions: [String: AnyCancellable] = [:]
    /// С какого момента ПК без связи (nil — с запуска Mac Utils) и когда пришёл последний `status`.
    private static var offlineSince: [String: Date] = [:]
    private static var wasOnline: Set<String> = []
    private static var statusAt: [String: Date] = [:]
    private static var portOpen: [String: Bool] = [:]
    private static var probeTimer: Timer?
    private static var wakeObserver: NSObjectProtocol?
    private static var hotKeyRegistered = false
    private static var started = false

    /// Клиент ПК: первый — общий `LinkCenter.client`.
    static func client(for id: String) -> LinkClient {
        if id == LinkRoster.mainID { return LinkCenter.client }
        if let client = extra[id] { return client }
        let client = LinkClient(signer: ShareIdentitySigner(), storage: store.pairStorage(for: id),
                                appVersion: LinkCenter.appVersion, macName: LinkCenter.macName, reportsAppName: false)
        extra[id] = client
        return client
    }

    static func start() {
        guard !started else { return }
        started = true
        roster = store.load()
        model.connect = { id, preset in connect(id, preset: preset) }
        model.addPC = { addPC() }
        model.removePC = { removePC($0) }
        model.canAdd = { roster.canAdd }
        model.hotKeyKeys = { HotKeyRegistry.combo(for: .connectPC).keys }
        model.openSettings = { SettingsWindowController.shared.show(section: .pc) }
        for id in roster.ids {
            let client = client(for: id)
            if id != LinkRoster.mainID { client.start() }
            subscribe(id, client)
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                extra.values.forEach { $0.retryNow() }
                probeNow()
            }
        }
        let timer = Timer(timeInterval: probeInterval, repeats: true) { _ in MainActor.assumeIsolated { probeNow() } }
        RunLoop.main.add(timer, forMode: .common)
        probeTimer = timer
        refresh()
        probeNow()
    }

    static func stop() {
        guard started else { return }
        started = false
        extra.values.forEach { $0.stop() }
        subscriptions = [:]
        probeTimer?.invalidate(); probeTimer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        syncHotKey(false)
    }

    // MARK: - Список

    private static func subscribe(_ id: String, _ client: LinkClient) {
        subscriptions[id] = Publishers.CombineLatest3(client.$state, client.$status, client.$pair)
            .receive(on: DispatchQueue.main)
            .sink { state, status, _ in
                MainActor.assumeIsolated {
                    if case .online = state {
                        wasOnline.insert(id); offlineSince[id] = nil
                    } else if wasOnline.contains(id) {
                        wasOnline.remove(id); offlineSince[id] = Date()
                    }
                    if status != nil { statusAt[id] = Date() }
                    refresh()
                }
            }
    }

    private static func addPC() -> String? {
        guard let id = roster.add() else { return nil }
        try? store.save(roster)
        let client = client(for: id)
        client.start()
        subscribe(id, client)
        refresh()
        return id
    }

    private static func removePC(_ id: String) {
        guard id != LinkRoster.mainID else { return }
        if let client = extra[id] {
            client.forget()  // ПК тоже забудет этот Mac, если на связи
            client.stop()
        }
        extra[id] = nil
        subscriptions[id] = nil
        roster.remove(id)
        try? store.save(roster)
        store.removePair(of: id)
        model.forgetPreset(of: id)
        offlineSince[id] = nil; statusAt[id] = nil; portOpen[id] = nil; wasOnline.remove(id)
        refresh()
    }

    static func refresh() {
        model.pcs = roster.ids.map { info(id: $0, client: client(for: $0)) }
        syncHotKey(started && model.primary != nil)
    }

    /// Что знает Mac о ПК — для меню и страницы.
    static func info(id: String, client: LinkClient) -> PCRemoteInfo {
        let pair = client.pair
        let status = client.status
        let link: PCRemoteInfo.Link
        switch client.state {
        case .notPaired: link = .notPaired
        case .pairing, .connecting: link = .connecting
        case .online: link = .online
        case .offline: link = .offline(since: offlineSince[id])
        }
        var power: PCRemoteInfo.Power?
        if let p = status?.power {
            switch p.source {
            case .battery: power = .battery(percent: p.percent)
            // «От сети» — только когда ДБЖ известен: без него «от сети» ничего не говорит.
            case .ac: power = p.via == nil ? nil : .ac
            case .unknown: power = nil
            }
        }
        return PCRemoteInfo(id: id, name: pair?.displayName ?? PCRemoteText.newPCName, host: pair?.host,
                            appName: status.flatMap { $0.app.isEmpty ? nil : $0.app }, link: link, rdpPort: portOpen[id],
                            session: status?.session.map { session($0, macNames: macNames) }, cpu: status?.load?.cpu, mem: status?.load?.mem,
                            updatePending: status?.update?.pending, uptime: status?.load?.uptime ?? status?.uptime,
                            power: power, statusAt: statusAt[id])
    }

    static func session(_ s: LinkSession, macNames: [String]) -> PCRemoteInfo.Session {
        let kind: PCRemoteInfo.Session.Kind = s.kind == .rdp ? .rdp : s.kind == .console ? .console : .unknown
        let state: PCRemoteInfo.Session.State
        switch s.state {
        case .active: state = .active
        case .locked: state = .locked
        case .disconnected: state = .disconnected
        case .unknown: state = .unknown
        }
        // `fromLinkedMac` и `clipboardViaRdp` у ПК одни на всех Mac на связи, а не на соединение: при двух Mac второй
        // получил бы те же значения. Поэтому «с этого Mac» — только по имени клиента RDP (Windows App передаёт до 15 символов).
        let fromThisMac = s.fromLinkedMac && macNames.contains { sameComputer(s.client, $0) }
        return .init(kind: kind, state: state, fromThisMac: fromThisMac, client: s.client, clipboardViaRDP: s.clipboardViaRdp)
    }

    /// Имена этого Mac, которые Windows App может передать как имя клиента RDP: «Имя компьютера» и LocalHostName.
    static var macNames: [String] {
        let local = (SCDynamicStoreCopyLocalHostName(nil) as String?) ?? ""
        return [LinkCenter.macName, local].filter { !$0.isEmpty }
    }

    /// Имя клиента RDP и имя Mac — то же правило, что у ПК (`linkMatch` в windows/server/rules.js), чтобы ПК и Mac
    /// одинаково решали «это тот Mac»: только A–Z, А–Я, Ё и цифры, без регистра; клиент — первые 15. Совпадение —
    /// равенство с первыми 15 символами имени (до или после чистки) или префикс, если короче ≥ 6 («MAC» не пройдёт).
    static func sameComputer(_ client: String, _ mac: String) -> Bool {
        func full<S: StringProtocol>(_ s: S) -> String {
            // A–Z, 0–9, А–Я (U+0410…U+042F) и Ё (U+0401) — как `[0-9A-ZА-ЯЁ]` у ПК.
            String(String.UnicodeScalarView(s.uppercased().unicodeScalars.filter {
                (0x41...0x5A).contains($0.value) || (0x30...0x39).contains($0.value) || (0x410...0x42F).contains($0.value) || $0.value == 0x401
            }))
        }
        let key = String(full(client).prefix(15))
        guard key.count >= 3 else { return false }
        let whole = full(mac)
        if key == full(mac.prefix(15)) || key == String(whole.prefix(15)) { return true }
        return min(key.count, whole.count) >= 6 && (whole.hasPrefix(key) || key.hasPrefix(whole))
    }

    // MARK: - Порт 3389

    /// Проверить порт RDP у всех ПК с адресом. Без адреса — не проверяем.
    static func probeNow() {
        guard started else { return }
        for id in roster.ids {
            guard let host = client(for: id).pair?.host, !host.isEmpty else { continue }
            let probe = self.probe
            Task {
                let open = await probe.probe(host: host, port: rdpPort, timeout: 3) != nil
                await MainActor.run {
                    guard portOpen[id] != open else { return }
                    portOpen[id] = open
                    refresh()
                }
            }
        }
    }

    // MARK: - Подключиться

    /// ⌃⌥⌘R: первый ПК с адресом.
    static func connectPrimary() {
        guard let pc = model.primary else {
            _ = Toast.show(RDPLauncher.Outcome.noAddress.problem ?? "", symbol: "exclamationmark.triangle.fill", tint: .orange)
            return
        }
        connect(pc.id, preset: nil)
    }

    /// Только по действию человека: кнопка, ⌃⌥⌘R, строка палитры.
    static func connect(_ id: String, preset: RDPPreset?) {
        guard let pc = model.pcs.first(where: { $0.id == id }) else { return }
        let chosen = preset ?? model.preset(for: id)
        // Два ПК с одним именем не должны писать один и тот же «<имя>.rdp»: Windows App мог бы открыть не тот.
        let sameName = model.pcs.filter { RDPFile.fileName(for: $0.name) == RDPFile.fileName(for: pc.name) }.count > 1
        let outcome = launcher.connect(name: pc.name, host: pc.host, preset: chosen, suffix: sameName ? pc.id : nil)
        Log.link.info("RDP: \(pc.id, privacy: .public) \(chosen.rawValue, privacy: .public) → \(String(describing: outcome), privacy: .public)")
        if let problem = outcome.problem {
            _ = Toast.show(problem, symbol: "exclamationmark.triangle.fill", tint: .orange)
        }
    }

    // MARK: - ⌃⌥⌘R и палитра

    private static func syncHotKey(_ wanted: Bool) {
        guard wanted != hotKeyRegistered else { return }
        hotKeyRegistered = wanted
        if wanted {
            let combo = HotKeyRegistry.combo(for: .connectPC)
            _ = HotKeyCenter.shared.register(id: HotKeyAction.connectPC.hotKeyID, keyCode: combo.keyCode, modifiers: combo.modifiers) {
                MainActor.assumeIsolated { AppAction(hotKey: .connectPC).run() }
            }
        } else {
            HotKeyCenter.shared.unregister(id: HotKeyAction.connectPC.hotKeyID)
        }
    }

    private static let actionPrefix = "pcRemote.connect."

    /// «Подключиться к «Мини-ПК»» — по строке на ПК с адресом; ⌃⌥⌘R — у первого.
    static func paletteActions() -> [FeaturePalette.Action] {
        guard started else { return [] }
        let primary = model.primary?.id
        return model.pcs.filter { $0.host?.isEmpty == false }.map { pc in
            FeaturePalette.Action(id: actionPrefix + pc.id, title: PCRemoteText.paletteTitle(pc.name),
                                  subtitle: PCRemoteText.paletteSubtitle(model.preset(for: pc.id)), symbol: "pc",
                                  keywords: PCRemoteText.paletteKeywords + [pc.name],
                                  keys: pc.id == primary ? HotKeyRegistry.combo(for: .connectPC).keys : [])
        }
    }

    static func runPaletteAction(_ id: String) {
        guard id.hasPrefix(actionPrefix) else { return }
        connect(String(id.dropFirst(actionPrefix.count)), preset: nil)
    }
}
