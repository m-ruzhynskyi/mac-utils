import Foundation
import MUCore
import MUDesign
import MULink
import MUPCPower
import MUPCRemote
import MUPCStatus
import SwiftUI

/// Перезагрузка, выключение и сон ПК из меню (MU Link §6.8). Команда — только по нажатию человека и после подтверждения
/// в строке ПК (`PCRemoteMenuRow`); сон и «Заблокировать» — сразу. Что строка показывает после команды — `PCPowerTracker`.
/// Пока этот ПК пропадает по нашей команде (и недолго после), «пропал — похоже, нет света» и «вероятно, выключился» о нём
/// молчат (`quiet`, `silences`); сроки — `PCPowerTracker`.
@MainActor
enum PCRemotePower {
    private(set) static var trackers: [String: PCPowerTracker] = [:]
    private static var lastOnline: [String: Bool] = [:]
    private static var timers: [String: DispatchWorkItem] = [:]
    static var defaults: UserDefaults = .standard
    static let key = "pcRemote.power."
    /// Перерисовать список ПК.
    static var refresh: () -> Void = {}
    /// Имя ПК для тостов.
    static var name: (String) -> String = { _ in PCRemoteText.newPCName }
    /// «Подключиться» в тосте «снова в сети».
    static var connect: (String) -> Void = { _ in }
    /// Тост Mac Utils (тесты подменяют).
    static var toast: (_ title: String, _ symbol: String, _ tint: Color, _ detail: String?, _ connectID: String?) -> Void = { title, symbol, tint, detail, id in
        if let id {
            _ = Toast.show(title, symbol: symbol, tint: tint, action: Toast.Action(title: L("Подключиться")) { PCRemotePower.connect(id) },
                           detail: detail, secondary: Toast.Action(title: L("Закрыть")) {}, duration: 12)
        } else {
            _ = Toast.show(title, symbol: symbol, tint: tint, detail: detail, duration: 8)
        }
    }

    /// Этот ПК пропадает по нашей команде: тревоги о его пропаже молчат (недолго — см. `PCPowerTracker.quiet`).
    static func quiet(_ id: String, now: Date = Date()) -> Bool { trackers[id]?.quiet(now: now) ?? false }

    /// Тост Moonlight об этом ПК не нужен: «пропал» и прочее — пока он пропадает по нашей команде; «вернулся» — ещё и сразу
    /// после нашей перезагрузки (свой тост «снова в сети» уже был).
    static func silences(_ event: PCEvent, id: String, now: Date = Date()) -> Bool {
        guard let t = trackers[id] else { return false }
        switch event {
        // «Вернулся» и «Sunshine не отвечает» сразу после нашей перезагрузки — не тревога (Sunshine стартует позже).
        case .back, .sunshineDown: return t.quietReturn(now: now)
        case .gone: return t.quiet(now: now)
        }
    }

    /// О каком ПК тосты монитора Moonlight: ПК с адресом из Moonlight, иначе первый (как панель, `PCPanelRules.moonlightPC`).
    static func moonlightID(_ pcs: [PCRemoteInfo], target: PCTarget,
                            aliases: @MainActor (String) -> [String] = { PCStatusCenter.monitor.aliases(of: $0) }) -> String {
        // То же сопоставление, что у монитора и панели: с другими адресами того же хоста Moonlight.
        PCPanelRules.moonlightPC(pcs, targetHost: target.host, aliases: aliases(target.host)) ?? LinkRoster.mainID
    }

    /// Тост монитора Moonlight (`PCStatusCenter.show`) не нужен: тот ПК, за которым он следит, пропадает по нашей команде.
    static func silencesMoonlight(_ event: PCEvent, target: PCTarget, pcs: [PCRemoteInfo], now: Date = Date()) -> Bool {
        silences(event, id: moonlightID(pcs, target: target), now: now)
    }

    /// ДБЖ приходит от первого ПК (`LinkCenter.client`, `PCPowerGlue`): «вероятно, выключился» молчит только о нём.
    static let upsID = LinkRoster.mainID

    static func installUPSQuiet(_ service: PCPowerService = .shared) {
        service.quietLinkDrop = { PCRemotePower.quiet(PCRemotePower.upsID) }
    }

    static func state(_ id: String) -> PCPowerState? { trackers[id]?.state }

    /// «Выключен с этого Mac» и «спит» переживают перезапуск Mac Utils.
    static func load(_ ids: [String]) {
        for id in ids where trackers[id] == nil {
            if let data = defaults.data(forKey: key + id), let s = try? JSONDecoder().decode(PCPowerState.self, from: data) {
                var t = PCPowerTracker(state: s)
                _ = t.tick(now: Date())   // «выключен с этого Mac» дольше `keptShown` — не показываем
                if t.state != nil { trackers[id] = t } else { defaults.removeObject(forKey: key + id) }
            }
        }
    }

    /// Умеет ли ПК на связи команды питания; nil — не на связи.
    static func support(_ client: LinkClient) -> PCPowerSupport? {
        guard case .online = client.state else { return nil }
        return client.capabilities.contains(LinkWire.Cap.powerCtl) ? .supported : .needsUpdate
    }

    static func canLock(_ client: LinkClient) -> Bool {
        guard case .online = client.state else { return false }
        return client.capabilities.contains(LinkWire.Cap.lock)
    }

    /// Ответ MU Link → ответ для строки.
    static func reply(_ r: LinkClient.CommandResult) -> PCPowerReply {
        switch r {
        case .done: return .done
        case .failed(let error): return PCPowerReply.from(error: error)
        case .noAnswer: return .noAnswer
        case .notConnected: return .notConnected
        case .unsupported: return .unsupported
        case .superseded: return .other("superseded")
        }
    }

    /// Перезагрузить, выключить, усыпить — человек уже подтвердил в строке ПК.
    static func send(_ id: String, _ action: PCPowerAction, force: Bool, client: LinkClient) {
        let command: LinkClient.PowerCommand
        switch action {
        case .restart: command = .restart(force: force)
        case .shutdown: command = .shutdown(force: force)
        case .sleep: command = .sleep
        }
        Log.link.info("Питание ПК: \(id, privacy: .public) — \(action.rawValue, privacy: .public)\(force ? " (принудительно)" : "", privacy: .public)")
        guard support(client) == .supported else {
            // Не на связи или старая MU Station — команда не уходит, ждать обрыва нечего.
            let why: PCPowerReply = support(client) == nil ? .notConnected : .unsupported
            update(id) { $0.reject(action, force: force, reply: why, now: Date()) }
            return
        }
        update(id) { $0.send(action, force: force, now: Date()) }
        client.power(command) { result in
            MainActor.assumeIsolated {
                Log.link.info("Питание ПК: \(id, privacy: .public) — ответ \(String(describing: result), privacy: .public)")
                update(id) { $0.reply(reply(result), now: Date()) }
            }
        }
    }

    /// «Заблокировать» из меню ⏻: итог — тостом (строке менять нечего).
    static func lock(_ id: String, client: LinkClient) {
        client.lock { result in
            MainActor.assumeIsolated {
                if result == .done {
                    toast(PCPowerText.lockedToast(name(id)), "lock.fill", .green, nil, nil)
                } else {
                    toast(result.text, "exclamationmark.triangle.fill", .orange, nil, nil)
                }
            }
        }
    }

    static func dismiss(_ id: String) { update(id) { $0.dismiss() } }

    /// Связь с ПК (подписка `PCRemoteCenter`): переход «на связи ↔ нет» двигает строку после команды.
    static func link(_ id: String, online: Bool) {
        guard lastOnline[id] != online else { return }
        lastOnline[id] = online
        guard trackers[id]?.state != nil else { return }
        var event: PCPowerEvent?
        update(id) { event = $0.link(online: online, now: Date()) }
        if let event { announce(event, id: id) }
    }

    /// ПК убран из списка.
    static func forget(_ id: String) {
        trackers[id] = nil; lastOnline[id] = nil
        timers.removeValue(forKey: id)?.cancel()
        defaults.removeObject(forKey: key + id)
    }

    private static func update(_ id: String, _ change: (inout PCPowerTracker) -> Void) {
        var t = trackers[id] ?? PCPowerTracker()
        change(&t)
        trackers[id] = t.state == nil ? nil : t
        if let s = t.persistent, let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: key + id) }
        else { defaults.removeObject(forKey: key + id) }
        schedule(id)
        refresh()
    }

    /// Следующий шаг по времени: «не выключился» через минуту, «не вернулся» через 5 мин, итоги гаснут.
    private static func schedule(_ id: String) {
        timers.removeValue(forKey: id)?.cancel()
        guard let deadline = trackers[id]?.nextDeadline else { return }
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                var event: PCPowerEvent?
                update(id) { event = $0.tick(now: Date()) }
                if let event { announce(event, id: id) }
            }
        }
        timers[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.5, deadline.timeIntervalSinceNow + 0.2), execute: work)
    }

    private static func announce(_ event: PCPowerEvent, id: String) {
        let pc = name(id)
        switch event {
        case .back(let after):
            toast(PCPowerText.backToast(pc), "power", .green, PCPowerText.backDetail(after), id)
        case .notBack:
            toast(PCPowerText.notBackToast(pc), "exclamationmark.triangle.fill", .orange, nil, nil)
        case .stuck(let action):
            toast(PCPowerText.stuckToast(pc, action), "exclamationmark.triangle.fill", .orange, nil, nil)
        }
    }
}
