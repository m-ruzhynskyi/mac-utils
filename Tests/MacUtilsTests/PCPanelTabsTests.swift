import Combine
import XCTest
import MUL10n
@testable import MacUtils
@testable import MUPCFiles
@testable import MUPCRemote
@testable import MUPCStatus
@testable import MUPower

/// Панель значка ПК с вкладками «ПК | Свет» и «Подключаться без окна Windows App» (winapp-hidden-1212): правила без окон.
@MainActor
final class PCPanelTabsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testStoredTabDefaultsToPC() {
        XCTAssertEqual(PCPanelTab.stored(nil), .pc)
        XCTAssertEqual(PCPanelTab.stored("light"), .light)
        XCTAssertEqual(PCPanelTab.stored("мусор"), .pc)
    }

    /// «Свет»: нет света — красная; отключение в ближайшие 30 мин — жёлтая; иначе ничего.
    func testLightDot() {
        let off = PowerPhase.off(since: now.addingTimeInterval(-600)), on = PowerPhase.on(since: now.addingTimeInterval(-3600))
        XCTAssertEqual(PCPanelRules.lightDot(phase: off, nextOutage: nil, now: now), .bad)
        XCTAssertEqual(PCPanelRules.lightDot(phase: on, nextOutage: now.addingTimeInterval(29 * 60), now: now), .warn)
        XCTAssertNil(PCPanelRules.lightDot(phase: on, nextOutage: now.addingTimeInterval(31 * 60), now: now))
        XCTAssertNil(PCPanelRules.lightDot(phase: on, nextOutage: now.addingTimeInterval(-60), now: now), "уже прошло")
        XCTAssertNil(PCPanelRules.lightDot(phase: on, nextOutage: nil, now: now))
        XCTAssertNil(PCPanelRules.lightDot(phase: .connecting, nextOutage: now.addingTimeInterval(60), now: now))
    }

    /// «ПК»: от батареи ДБЖ или событие за 15 мин — жёлтая.
    func testPCDot() {
        var pc = PCRemoteInfo(id: "main", name: "ПК", power: .ac)
        XCTAssertNil(PCPanelRules.pcDot([pc], now: now))
        pc.power = .battery(percent: 64)
        XCTAssertEqual(PCPanelRules.pcDot([pc], now: now), .warn)
        pc.power = .ac
        pc.events = [.init(.rdpDisconnected, at: now.addingTimeInterval(-10 * 60))]
        XCTAssertEqual(PCPanelRules.pcDot([pc], now: now), .warn)
        pc.events = [.init(.rdpDisconnected, at: now.addingTimeInterval(-20 * 60))]
        XCTAssertNil(PCPanelRules.pcDot([pc], now: now), "старое событие — без точки")
        XCTAssertNil(PCPanelRules.pcDot([], now: now))
    }

    /// ПК из Moonlight: с тем же адресом, иначе первый; Moonlight не настроен — никакой.
    func testMoonlightPC() {
        let pcs = [PCRemoteInfo(id: "main", name: "Мини", host: "mini-pc"), PCRemoteInfo(id: "pc-2", name: "Рабочий", host: "100.64.0.9")]
        XCTAssertEqual(PCPanelRules.moonlightPC(pcs, targetHost: "100.64.0.9"), "pc-2")
        XCTAssertEqual(PCPanelRules.moonlightPC(pcs, targetHost: "MINI-PC"), "main")
        XCTAssertNil(PCPanelRules.moonlightPC(pcs, targetHost: "10.0.0.1"), "адрес не совпал, у первого свой адрес — это другой ПК")
        XCTAssertNil(PCPanelRules.moonlightPC(pcs, targetHost: nil))
        XCTAssertNil(PCPanelRules.moonlightPC([pcs[1]], targetHost: "10.0.0.1"))
        // У первого адреса нет (не связан) — его адрес и так из Moonlight.
        let hostless = [PCRemoteInfo(id: "main", name: "Мини"), pcs[1]]
        XCTAssertEqual(PCPanelRules.moonlightPC(hostless, targetHost: "10.0.0.1"), "main")
    }

    /// pc-row-fix1 MEDIUM-1: в Moonlight ПК по имени Tailscale, в MU Link — по IP: узнаём по псевдонимам из Moonlight,
    /// а чужой ПК (первый) под ним не подставляется.
    func testMoonlightPCByAliasNotByFallback() {
        let pcs = [PCRemoteInfo(id: "main", name: "PC", host: "100.64.0.9"), PCRemoteInfo(id: "pc-2", name: "ptah", host: "100.64.0.7")]
        XCTAssertEqual(PCPanelRules.moonlightPC(pcs, targetHost: "ptah.tail1234.ts.net", aliases: ["100.64.0.7"]), "pc-2")
        XCTAssertNil(PCPanelRules.moonlightPC(pcs, targetHost: "ptah.tail1234.ts.net"), "без псевдонима — не «PC»")
        let id = PCPanelRules.moonlightPC(pcs, targetHost: "ptah.tail1234.ts.net")
        XCTAssertEqual(PCPanelRules.desktopRow(pcs[0], moonlightID: id), .other(PCTarget(host: "100.64.0.9", name: "PC", source: .link)),
                       "«PC» открывает свой адрес, а не ПК из Moonlight")
        XCTAssertEqual(PCPanelRules.rosterPC(pcs, host: "100.64.0.7:47989"), "pc-2")
        XCTAssertEqual(PCPanelRules.rosterPC(pcs, host: "ptah.tail1234.ts.net", aliases: ["100.64.0.7"]), "pc-2")
        XCTAssertNil(PCPanelRules.rosterPC(pcs, host: "100.64.0.8"), "нет в MU Link — nil, без «первого»")
    }

    /// pc-row-fix2: монитор слушает MU Link того ПК, чей адрес проверяет (ptah), а не всегда первого («PC»).
    func testStatusMonitorListensToLinkOfItsOwnPC() {
        let pcs = [PCRemoteInfo(id: "main", name: "PC", host: "100.110.229.14"), PCRemoteInfo(id: "pc-2", name: "ptah", host: "100.83.27.65")]
        let ptah = PCTarget(host: "100.83.27.65", name: "ptah", source: .moonlight)
        XCTAssertEqual(PCStatusCenter.linkID(target: ptah, pcs: pcs, aliases: { [$0] }), "pc-2")
        let byName = PCTarget(host: "ptah.tail1234.ts.net", name: "ptah", source: .moonlight)
        XCTAssertEqual(PCStatusCenter.linkID(target: byName, pcs: pcs, aliases: { [$0, "100.83.27.65"] }), "pc-2", "другой адрес того же хоста Moonlight")
        XCTAssertEqual(PCStatusCenter.linkID(target: byName, pcs: pcs, aliases: { [$0] }), "main",
                       "не нашёлся — первый (монитор сам не примешает его сведения к чужому адресу)")
        XCTAssertEqual(PCStatusCenter.linkID(target: nil, pcs: pcs, aliases: { [$0] }), "main")
    }

    /// Сколько молчит строка (для зависшего стрима другого ПК): только с известного момента и если и RDP молчит.
    func testOfflineSince() {
        let since = Date(timeIntervalSince1970: 1_000_000)
        let gone = PCRemoteInfo(id: "pc-2", name: "ptah", host: "100.64.0.7", link: .offline(since: since), rdpPort: false)
        XCTAssertEqual(PCPanelRules.offlineSince(gone), since)
        var rdp = gone; rdp.rdpPort = true
        XCTAssertNil(PCPanelRules.offlineSince(rdp), "RDP отвечает — ПК на месте")
        XCTAssertNil(PCPanelRules.offlineSince(PCRemoteInfo(id: "pc-2", name: "ptah", link: .offline(since: nil))))
        XCTAssertNil(PCPanelRules.offlineSince(PCRemoteInfo(id: "pc-2", name: "ptah", link: .online)))
    }

    /// pc-row-fix3 LOW-2: адрес монитора из самого MU Link — всегда первый ПК, что бы ни слушали до этого.
    func testLinkIDStaysMainForLinkSource() {
        let pcs = [PCRemoteInfo(id: "main", name: "PC", host: "100.110.229.14"), PCRemoteInfo(id: "pc-2", name: "ptah", host: "100.83.27.65")]
        let fromLink = PCTarget(host: "100.83.27.65", name: "ptah", source: .link)
        XCTAssertEqual(PCStatusCenter.linkID(target: fromLink, pcs: pcs, aliases: { [$0] }), "main")
        let manual = PCTarget(host: "100.83.27.65", name: "ptah", source: .manual)
        XCTAssertEqual(PCStatusCenter.linkID(target: manual, pcs: pcs, aliases: { [$0] }), "pc-2")
    }

    /// pc-row-fix3 LOW-4: подписка монитора на MU Link — одна, при смене ПК прежняя отменяется, повторный запуск не двоит.
    @MainActor
    func testLinkFollowerSwitchesAndNeverDoubles() {
        var live: [String: Int] = [:], subscribed: [String] = []
        let follower = LinkFollower { id in
            subscribed.append(id)
            live[id, default: 0] += 1
            return AnyCancellable { live[id, default: 0] -= 1 }
        }
        XCTAssertTrue(follower.follow("main"))
        XCTAssertFalse(follower.follow("main"), "тот же ПК — без новой подписки")
        XCTAssertTrue(follower.follow("pc-2"), "список пришёл — ПК монитора нашёлся")
        XCTAssertEqual(live, ["main": 0, "pc-2": 1], "прежняя подписка отменена")
        XCTAssertTrue(follower.follow("main"), "ПК убрали — снова первый")
        XCTAssertEqual(live, ["main": 1, "pc-2": 0])
        follower.stop()
        XCTAssertEqual(live.values.reduce(0, +), 0, "stop — подписок нет")
        XCTAssertNil(follower.id)
        XCTAssertTrue(follower.follow("main"), "после stop — подписаться снова")
        XCTAssertFalse(follower.follow("main"))
        XCTAssertEqual(live.values.reduce(0, +), 1, "повторный запуск — одна подписка")
        XCTAssertEqual(subscribed, ["main", "pc-2", "main", "main"])
    }

    /// pc-row-fix3 MEDIUM-1: «На <ПК>» на полке и подпись зоны — имя ПК, куда реально уходят файлы (пара первого ПК),
    /// а не ПК монитора (ptah из Moonlight).
    func testFilesTargetNamesThePCFilesGoTo() {
        XCTAssertEqual(PCFilesCenter.shelfTitle(pcName: "PC"), "На PC")
        XCTAssertEqual(PCFilesCenter.shelfTitle(pcName: nil), "На ПК")
        XCTAssertEqual(PCFileDropZone.destination(folder: "Рабочий стол\\С Mac", pcName: "PC"), "уйдут на «PC» в «Рабочий стол\\С Mac»")
        XCTAssertEqual(PCFileDropZone.destination(folder: "Рабочий стол\\С Mac", pcName: nil), "уйдут на ПК в «Рабочий стол\\С Mac»")
    }

    /// «Рабочий стол» у каждого ПК с адресом (pc-row-desk-1221): ПК из Moonlight — основной, другой — по своему адресу.
    func testDesktopRowForEveryPC() {
        let main = PCRemoteInfo(id: "main", name: "PC", host: "100.64.0.9")
        let ptah = PCRemoteInfo(id: "pc-2", name: "ptah", host: " 100.64.0.7 ")
        XCTAssertEqual(PCPanelRules.desktopRow(main, moonlightID: "main"), .main)
        XCTAssertEqual(PCPanelRules.desktopRow(ptah, moonlightID: "main"), .other(PCTarget(host: "100.64.0.7", name: "ptah", source: .link)))
        XCTAssertEqual(PCPanelRules.desktopRow(main, moonlightID: nil), .other(PCTarget(host: "100.64.0.9", name: "PC", source: .link)),
                       "Moonlight не настроен — всё равно кнопка по адресу ПК")
        XCTAssertNil(PCPanelRules.desktopRow(PCRemoteInfo(id: "pc-3", name: "Новый"), moonlightID: "main"), "без адреса — открывать нечего")
        XCTAssertNil(PCPanelRules.desktopRow(PCRemoteInfo(id: "pc-3", name: "Новый", host: "  "), moonlightID: "main"))
    }

    /// Одна строка состояния: монитор Moonlight; ДБЖ — один раз (у ПК без связи — из MU Link с давностью); RDP недоступен.
    func testMoonlightStatus() {
        let saved = MUL10n.language
        MUL10n.language = .ru
        defer { MUL10n.language = saved }
        var pc = PCRemoteInfo(id: "main", name: "ПК", host: "h", link: .offline(since: nil), rdpPort: false, power: .ac,
                              statusAt: now.addingTimeInterval(-3600))
        let gone = PCPanelRules.moonlightStatus(state: .gone, headline: "Нет 1 ч — похоже, нет света", detail: "Молчат и ПК, и его Tailscale",
                                                pc: pc, now: now)
        XCTAssertEqual(gone.tone, .warn)
        XCTAssertFalse(gone.reachable)
        XCTAssertTrue(gone.detail.hasPrefix("Молчат и ПК, и его Tailscale · ДБЖ:"), gone.detail)
        XCTAssertTrue(gone.detail.hasSuffix("RDP недоступен"), gone.detail)
        pc.link = .online
        pc.rdpPort = true
        let online = PCPanelRules.moonlightStatus(state: .online, headline: "В сети 3 ч", detail: "пинг 18 мс · ДБЖ: от сети", pc: pc, now: now)
        XCTAssertEqual(online.detail, "пинг 18 мс · ДБЖ: от сети", "ДБЖ не повторяется")
        XCTAssertEqual(online.tone, .ok)
        XCTAssertTrue(online.reachable)
        XCTAssertEqual(PCPanelRules.moonlightStatus(state: .checking, headline: "", detail: "", pc: pc, now: now).tone, .mute)
    }

    /// Без окна Windows App — только когда включено и есть «Универсальный доступ»; иначе как обычно.
    func testOpenerHidesOnlyWithAccessibility() {
        XCTAssertTrue(WindowsAppOpener.hidesWindow(enabled: true, accessibility: true))
        XCTAssertFalse(WindowsAppOpener.hidesWindow(enabled: true, accessibility: false))
        XCTAssertFalse(WindowsAppOpener.hidesWindow(enabled: false, accessibility: true))
    }

    func testHiddenToggleSubtitle() {
        XCTAssertNotEqual(WindowsAppHiddenToggle.subtitle(enabled: true, accessibility: false),
                          WindowsAppHiddenToggle.subtitle(enabled: true, accessibility: true), "без доступа — причина")
        XCTAssertEqual(WindowsAppHiddenToggle.subtitle(enabled: false, accessibility: false),
                       WindowsAppHiddenToggle.subtitle(enabled: true, accessibility: true))
    }
}
