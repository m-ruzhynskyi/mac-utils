import Foundation

/// Состояние ПК в строке меню (ТЗ, функция 3).
package enum PCState: Equatable, Sendable {
    /// Адреса ПК нет: ни в Moonlight, ни в MU Link, ни вручную. Значка нет, проверок нет.
    case noAddress
    /// Только запустились, проснулись или вернулся интернет — ждём первой проверки (или 60 с тишины).
    case checking
    /// Sunshine отвечает на порту Moonlight.
    case online
    /// ПК жив (Tailscale-пир в сети или MU Link на связи), а порт Moonlight молчит.
    case sunshineDown
    /// Молчат и ПК, и его Tailscale дольше 60 с — похоже, нет света.
    case gone
    /// У самого Mac нет сети (или Wi-Fi без интернета: Tailscale на Mac не в сети) — про ПК ничего сказать нельзя.
    case macOffline
    /// На Mac выключен Tailscale — адрес ПК в Tailscale недоступен, но ПК тут ни при чём.
    case tailscaleOff
}

/// Результат одной проверки.
package struct PCProbe: Equatable, Sendable {
    /// Есть ли сеть у Mac (Wi-Fi, кабель или сотовая — не только туннель Tailscale).
    package var macOnline: Bool
    /// Порт Moonlight (47989) принял TCP-подключение.
    package var sunshine: Bool
    /// Пир Tailscale с этим адресом `Online`; nil — нет CLI, ошибка или пир не найден.
    package var tailscale: Bool?
    /// MU Link на связи (Mac Utils Share на ПК отвечает).
    package var link: Bool
    /// Tailscale на самом Mac выключен (`BackendState` не `Running`), а адрес ПК — в Tailscale.
    package var macTailscaleOff: Bool

    package init(macOnline: Bool = true, sunshine: Bool, tailscale: Bool? = nil, link: Bool = false, macTailscaleOff: Bool = false) {
        self.macOnline = macOnline; self.sunshine = sunshine; self.tailscale = tailscale; self.link = link
        self.macTailscaleOff = macTailscaleOff
    }

    /// Хоть что-то от ПК отвечает.
    package var pcAlive: Bool { sunshine || tailscale == true || link }
}

/// Что показать пользователю (свои окна Mac Utils, не системные уведомления).
package enum PCEvent: Equatable, Sendable {
    /// ПК пропал; `lastHeard` — когда отвечал в последний раз.
    case gone(lastHeard: Date)
    /// ПК жив, а Sunshine молчит дольше `sunshineGrace`.
    case sunshineDown
    /// ПК снова в сети после пропажи; `away` — сколько не было (nil — с запуска не видели).
    case back(away: TimeInterval?)
}

/// Переходы состояний — чистая функция от проверок и времени, без сети и таймеров.
package struct PCStatusMachine: Sendable {
    /// Сколько тишины от всех сигналов ПК считается «пропал».
    package static let goneAfter: TimeInterval = 60
    /// Сколько Sunshine может молчать при живом ПК до окна «Sunshine не отвечает», если ПК жив по MU Link
    /// (надёжно: Mac Utils Share отвечает сам). После загрузки ПК Sunshine стартует позже.
    package static let sunshineGrace: TimeInterval = 30
    /// То же, если живость — только по Tailscale: `Online` пира отстаёт от пропажи ПК на десятки секунд,
    /// а при пропаже света Sunshine останавливается раньше Tailscale — иначе первым было бы ложное окно.
    package static let sunshineGraceTailscaleOnly: TimeInterval = 150
    /// Разрыв между проверками больше этого (3 интервала по 10 с) — Mac спал: тишина не считается.
    package static let wakeGap: TimeInterval = 30

    package private(set) var state: PCState = .checking
    /// С какого момента текущее состояние: «в сети с …», «нет с …».
    package private(set) var since: Date?
    /// Когда ПК отвечал в последний раз (любой сигнал).
    package private(set) var lastHeard: Date?
    /// Переход «в сеть» видели: из «пропал» или «Sunshine не отвечает». После запуска и пробуждения — нет, и тогда
    /// `since` — лишь начало наблюдения, а не то, сколько ПК в сети.
    package private(set) var sawComingOnline = false

    /// Отсчёт тишины, если ПК ещё не слышали после запуска, пробуждения или возврата сети.
    private var silenceFrom: Date
    /// С какого момента ПК пропал (для «не было X»); nil — не пропадал.
    private var goneFrom: Date?
    private var goneFromKnown = false
    /// ПК видели живым с запуска: только тогда «пропал» — новость.
    private var seenAlive = false
    private var sunshineLostAt: Date?
    private var sunshineAnnounced = false
    /// Время прошлой проверки: большой разрыв — сон Mac (в том числе тёмное пробуждение без `didWake`).
    private var lastUpdate: Date?

    package init(now: Date) { silenceFrom = now }

    /// Mac проснулся: сначала проверка. Время сна не считается тишиной ПК.
    package mutating func wake(now: Date) {
        state = .checking
        since = nil
        silenceFrom = now
        sunshineLostAt = nil
        lastUpdate = now
    }

    /// Очередная проверка. Возвращает события для окон (обычно пусто).
    package mutating func update(_ probe: PCProbe, now: Date) -> [PCEvent] {
        defer { lastUpdate = now }
        if let last = lastUpdate, now.timeIntervalSince(last) > Self.wakeGap {
            // Проверки не было дольше трёх интервалов — Mac спал. Как после `wake`: сначала проверка, без окон.
            wake(now: now)
        }
        guard probe.macOnline, !probe.macTailscaleOff else {
            let blind: PCState = probe.macOnline ? .tailscaleOff : .macOffline
            if state != blind { state = blind; since = now }
            silenceFrom = now
            sunshineLostAt = nil
            return []
        }
        if state == .macOffline || state == .tailscaleOff { state = .checking; since = nil }
        var events: [PCEvent] = []
        if probe.pcAlive {
            lastHeard = now
            seenAlive = true
        }
        if probe.sunshine {
            if state != .online {
                since = now
                sawComingOnline = state == .gone || state == .sunshineDown
            }
            if let from = goneFrom {
                events.append(.back(away: goneFromKnown ? now.timeIntervalSince(from) : nil))
                goneFrom = nil
            }
            state = .online
            sunshineLostAt = nil
            sunshineAnnounced = false
        } else if probe.pcAlive {
            if state != .sunshineDown { since = now }
            if sunshineLostAt == nil { sunshineLostAt = now }
            state = .sunshineDown
            let grace = probe.link ? Self.sunshineGrace : Self.sunshineGraceTailscaleOnly
            if !sunshineAnnounced, let lost = sunshineLostAt, now.timeIntervalSince(lost) >= grace {
                sunshineAnnounced = true
                events.append(.sunshineDown)
            }
        } else {
            let quietFrom = max(lastHeard ?? silenceFrom, silenceFrom)
            if now.timeIntervalSince(quietFrom) > Self.goneAfter {
                if state != .gone {
                    let wasAlive = seenAlive && lastHeard != nil
                    state = .gone
                    since = lastHeard ?? silenceFrom
                    if goneFrom == nil { goneFrom = lastHeard ?? silenceFrom; goneFromKnown = lastHeard != nil }
                    if wasAlive { events.append(.gone(lastHeard: lastHeard ?? quietFrom)) }
                }
                sunshineLostAt = nil
                sunshineAnnounced = false
            } else if state == .checking || state == .noAddress {
                state = .checking
            }
            // Иначе — прежнее состояние, пока не прошло 60 с тишины (один пропущенный ответ — ещё не «пропал»).
        }
        return events
    }
}

/// «3 ч 12 мин», «2 дн 4 ч», «5 мин», «меньше минуты».
package func pcDuration(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds))
    let d = s / 86_400, h = s % 86_400 / 3600, m = s % 3600 / 60
    if d > 0 { return L("%lld дн %lld ч", d, h) }
    if h > 0 { return L("%lld ч %lld мин", h, m) }
    if m > 0 { return L("%lld мин", m) }
    return L("меньше минуты")
}
