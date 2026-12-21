import Foundation
import MULink
import MUPCRemote
import MUPCStatus
import MUPower

/// Вкладки панели значка ПК (winapp-hidden-1212, вариант 1): «ПК» и «Свет». Последняя выбранная — `Pref.pcPanelTab`.
enum PCPanelTab: String, CaseIterable, Sendable {
    case pc, light

    var title: String {
        switch self {
        case .pc: return L("ПК")
        case .light: return L("Свет")
        }
    }

    static func stored(_ raw: String?) -> PCPanelTab { raw.flatMap(PCPanelTab.init(rawValue:)) ?? .pc }
}

/// Точка на вкладке: там важное, пока смотрят другую.
enum PCPanelDot: Equatable, Sendable {
    case bad, warn
}

/// Правила панели без интерфейса (для тестов).
enum PCPanelRules {
    /// Отключение «скоро» — точка на «Свет» ещё до него.
    static let outageSoon: TimeInterval = 30 * 60
    /// Событие ПК «новое» — точка на «ПК».
    static let eventFresh: TimeInterval = 15 * 60

    /// «Свет»: нет света — красная; свет есть, но отключение по графику в ближайшие 30 мин — жёлтая.
    static func lightDot(phase: PowerPhase, nextOutage: Date?, now: Date) -> PCPanelDot? {
        if phase.isOff { return .bad }
        guard case .on = phase, let nextOutage else { return nil }
        let left = nextOutage.timeIntervalSince(now)
        return left > 0 && left <= outageSoon ? .warn : nil
    }

    /// «ПК»: какой-то ПК от батареи ДБЖ или пришло событие ПК за последние 15 мин — жёлтая.
    static func pcDot(_ pcs: [PCRemoteInfo], now: Date) -> PCPanelDot? {
        let onBattery = pcs.contains { if case .battery = $0.power { return true }; return false }
        let fresh = pcs.contains { $0.events.contains { now.timeIntervalSince($0.at) <= eventFresh } }
        return onBattery || fresh ? .warn : nil
    }

    /// Какой ПК из списка — тот, что в Moonlight: с тем же адресом, иначе первый (`LinkRoster.mainID`: его адрес и так
    /// берётся из Moonlight). nil — Moonlight не настроен.
    static func moonlightPC(_ pcs: [PCRemoteInfo], targetHost: String?) -> String? {
        guard let targetHost else { return nil }
        if let same = pcs.first(where: { $0.host?.caseInsensitiveCompare(targetHost) == .orderedSame }) { return same.id }
        return pcs.contains { $0.id == LinkRoster.mainID } ? LinkRoster.mainID : nil
    }

    /// Чей «Рабочий стол» в строке ПК: основного (монитор Moonlight, ⌃⌥⌘W) или другого по его адресу.
    enum DesktopRow: Equatable {
        case main
        case other(PCTarget)
    }

    /// У каждого ПК с адресом — «Рабочий стол» (pc-row-desk-1221); строка ПК из Moonlight — основной, остальные — по
    /// своему адресу. Без адреса (и не основной) — кнопки нет: открывать нечего.
    static func desktopRow(_ pc: PCRemoteInfo, moonlightID: String?) -> DesktopRow? {
        if pc.id == moonlightID { return .main }
        guard let host = pc.host?.trimmingCharacters(in: .whitespaces), !host.isEmpty else { return nil }
        return .other(PCTarget(host: host, name: pc.name, source: .link))
    }

    /// Одна строка состояния ПК из Moonlight: монитор Moonlight (пинг, Tailscale, «похоже, нет света»), ДБЖ — один раз
    /// (у ПК на связи его уже пишет монитор), «RDP недоступен» — из проверки порта 3389.
    static func moonlightStatus(state: PCState, headline: String, detail: String, pc: PCRemoteInfo, now: Date) -> PCRemoteMenuStatus {
        var parts = detail.isEmpty ? [] : [detail]
        if state != .online, let power = PCRemoteText.powerText(pc, now: now) { parts.append(power) }
        if let rdp = PCRemoteText.rdpText(pc) { parts.append(rdp) }
        let tone: PCRemoteMenuStatus.Tone
        switch state {
        case .online: tone = .ok
        case .gone, .sunshineDown, .tailscaleOff, .macOffline: tone = .warn
        case .checking, .noAddress: tone = .mute
        }
        return PCRemoteMenuStatus(headline: headline, detail: parts.joined(separator: " · "), tone: tone,
                                  reachable: state == .online || pc.isReachable)
    }
}
