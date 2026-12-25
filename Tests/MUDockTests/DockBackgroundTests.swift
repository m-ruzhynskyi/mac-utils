import AppKit
import MUCore
import MUL10n
import SwiftUI
import XCTest
@testable import MUDock

/// «Фоновые программы». Программы, часы и расход — подменные: настоящие программы не закрываем и не читаем.
@MainActor
final class DockBackgroundTests: XCTestCase {
    private let day = DockBackgroundRules.day
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var uptime: TimeInterval = 1000
    private var cpu: [pid_t: TimeInterval] = [:]
    private var sent: [String] = []
    private var settings = DockSettings()

    private func app(_ pid: pid_t, _ id: String?, launched: Date? = nil) -> DockApp { DockApp(pid: pid, name: id ?? "?", bundleID: id, launched: launched) }
    private func entry(_ pid: pid_t, _ id: String, launched: Date? = nil, _ policy: NSApplication.ActivationPolicy = .accessory) -> DockAppList.Entry {
        DockAppList.Entry(app: app(pid, id, launched: launched), policy: policy, isHidden: false)
    }

    private func defaults() throws -> UserDefaults {
        let suite = "dock-background-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func background(_ defaults: UserDefaults) -> DockBackground {
        DockBackground(access: DockBackgroundAccess(path: { "/Applications/\($0).app" }, load: { [unowned self] in (cpu[$0] ?? 0, 1_000_000) },
                                                    boot: { [start] in start.addingTimeInterval(-3600) }, now: { [unowned self] in now }),
                       control: DockAppControl(own: 1, bundleID: { ["a", "b", "c"][Int($0) % 10] }, send: { [unowned self] in sent.append("\($0) \($1)") }, quitSelf: {}),
                       defaults: defaults)
    }

    private func pass(_ seconds: TimeInterval) { now += seconds; uptime += seconds }

    private func scan(_ background: DockBackground, _ list: [DockAppList.Entry], windows: Set<pid_t> = [], skips: (String?) -> Bool = { _ in false }) {
        background.scan(list, withWindows: windows, settings: settings, own: 1, uptime: uptime, skips: skips)
    }

    /// Mac Utils работал всё это время: отметки идут без перерыва.
    private func watch(_ background: DockBackground, days: Double, front: String? = nil) {
        pass(days * day)
        background.note(front: front.map { (99, $0) }, uptime: uptime)
    }

    // MARK: Наблюдение

    func testUsageRestartsAfterBlindTime() {
        var usage = DockUsage(now: start)
        usage.note("a", now: start.addingTimeInterval(5 * day))
        let last = start.addingTimeInterval(5 * day)
        var short = usage
        short.resume(now: last.addingTimeInterval(DockUsage.gap - 1), boot: start)
        XCTAssertEqual(short.since, start, "короткий перезапуск — не перерыв")
        var off = usage
        off.resume(now: last.addingTimeInterval(2 * day), boot: last.addingTimeInterval(2 * day - 60))
        XCTAssertEqual(off.since, start, "Mac был выключен: открыть программу было некому")
        var blind = usage
        blind.resume(now: last.addingTimeInterval(2 * day), boot: start)
        XCTAssertEqual(blind.since, last.addingTimeInterval(2 * day), "Mac Utils не работал — могли открывать без нас")
        XCTAssertEqual(blind.last["a"], last)
        var back = usage
        back.note("b", now: start)
        XCTAssertEqual(back.last, ["b": start], "часы перевели назад")
    }

    func testNothingIsKeptWhileOff() throws {
        let defaults = try defaults(), first = background(defaults)
        first.note(front: (5, "a"), uptime: uptime)
        XCTAssertNil(defaults.data(forKey: DockBackground.key), "плитка выключена — не записываем")
        first.start()
        first.note(front: (5, "a"), uptime: uptime)
        first.stop()
        let second = background(defaults)
        second.start()
        XCTAssertEqual(second.usage?.last["a"], now)
        second.erase()
        XCTAssertNil(defaults.data(forKey: DockBackground.key))
        XCTAssertTrue(second.rows.isEmpty)
    }

    // MARK: Кого показываем и что предлагаем

    func testListed() {
        func listed(_ path: String?, _ policy: NSApplication.ActivationPolicy = .accessory, id: String = "x", pid: pid_t = 5) -> Bool {
            DockBackgroundRules.isListed(app(pid, id), policy: policy, path: path, own: 1)
        }
        XCTAssertTrue(listed("/Applications/A.app"))
        XCTAssertTrue(listed("/System/Applications/Notes.app", .regular), "обычная программа с закрытыми окнами")
        XCTAssertFalse(listed("/System/Library/CoreServices/Dock.app"), "служба macOS")
        XCTAssertFalse(listed("/Applications/A.app/Contents/Library/LoginItems/Helper.app"), "помощник внутри программы")
        XCTAssertFalse(listed("/usr/local/bin/tool"))
        XCTAssertFalse(listed(nil))
        XCTAssertFalse(listed("/Applications/A.app", .prohibited))
        XCTAssertFalse(listed("/Applications/Mac Utils.app", pid: 1), "сам Mac Utils")
        XCTAssertFalse(listed("/System/Library/CoreServices/Finder.app", .regular, id: DockSettings.finder))
    }

    private func row(_ idle: DockIdleApp, watched: Double = 10, used: Double? = nil, after: Int = 7, kept: Set<String> = []) -> DockBackgroundRow {
        var usage = DockUsage(now: start)
        let now = start.addingTimeInterval(watched * day)
        if let used, let id = idle.app.bundleID { usage.note(id, now: now.addingTimeInterval(-used * day)) }
        usage.note(nil, now: now)
        return DockBackgroundRules.rows([idle], usage: usage, now: now, boot: start.addingTimeInterval(-3600), suggestAfter: after, kept: kept)[0]
    }

    func testSuggestsOnlyWhenEverythingFits() {
        let quiet = DockIdleApp(app: app(5, "a"))
        XCTAssertTrue(row(quiet).isSuggested)
        XCTAssertEqual(row(quiet).status, .unseen(days: 10))
        XCTAssertTrue(row(quiet, used: 8).isSuggested)
        XCTAssertEqual(row(quiet, used: 8).status, .opened(daysAgo: 8))
        XCTAssertFalse(row(quiet, used: 6.9).isSuggested, "открывали недавно")
        XCTAssertFalse(row(quiet, watched: 6.9).isSuggested, "первую неделю не предлагаем")
        XCTAssertFalse(row(quiet, watched: 100, after: 0).isSuggested, "«Никогда»")
        XCTAssertTrue(row(quiet, watched: 3, after: 3).isSuggested)
        XCTAssertFalse(row(quiet, kept: ["a"]).isSuggested)
        XCTAssertEqual(row(quiet, kept: ["a"]).status, .kept)
        XCTAssertFalse(row(DockIdleApp(app: app(5, "a"), isSystem: true)).isSuggested, "часть macOS")
        XCTAssertFalse(row(DockIdleApp(app: app(5, "a"), cpu: nil)).isSuggested, "нагрузку ещё не измерили")
        XCTAssertFalse(row(DockIdleApp(app: app(5, nil))).isSuggested)
        let busy = row(DockIdleApp(app: app(5, "a"), cpu: 6.2))
        XCTAssertFalse(busy.isSuggested)
        XCTAssertEqual(busy.status, .busy(6))
    }

    func testLaunchByHandCountsAsOpening() {
        let late = start.addingTimeInterval(8 * day)
        XCTAssertFalse(row(DockIdleApp(app: app(5, "a", launched: late))).isSuggested, "запустили два дня назад")
        XCTAssertTrue(row(DockIdleApp(app: app(5, "a", launched: start.addingTimeInterval(-3500)))).isSuggested, "запустилась вместе с Mac")
    }

    func testOrder() {
        var usage = DockUsage(now: start)
        usage.note("new", now: start.addingTimeInterval(1 * day))
        let now = start.addingTimeInterval(10 * day)
        usage.note("fresh", now: now)
        let rows = DockBackgroundRules.rows([app(1, "fresh"), app(2, "new"), app(3, "old"), app(4, "Kept")].map { DockIdleApp(app: $0) }, usage: usage, now: now,
                                            boot: start, suggestAfter: 7, kept: ["Kept"])
        XCTAssertEqual(rows.map(\.app.name), ["old", "new", "fresh", "Kept"], "сначала предложения, самые забытые первыми")
        XCTAssertEqual(rows.map(\.isSuggested), [true, true, false, false])
    }

    // MARK: Список и закрытие

    func testScanSkipsWindowsHiddenAndSecret() throws {
        let background = background(try defaults())
        background.start()
        settings.setHidden(true, "b")
        let list = [entry(10, "a"), entry(11, "b"), entry(12, "c"), entry(20, "d")]
        scan(background, list, windows: [20], skips: { $0 == "c" })
        XCTAssertEqual(background.rows.map(\.app.pid), [10])
    }

    func testBusyIsMeasuredOverMinute() throws {
        let background = background(try defaults())
        background.start()
        watch(background, days: 8)
        scan(background, [entry(10, "a")])
        XCTAssertEqual(background.tile.suggested, 0, "ещё не измерили")
        pass(60)
        cpu[10] = 0.3
        scan(background, [entry(10, "a")])
        XCTAssertEqual(background.tile.suggested, 1)
        pass(60)
        cpu[10] = 6.3
        scan(background, [entry(10, "a")])
        XCTAssertEqual(background.rows[0].status, .busy(10))
        XCTAssertEqual(background.tile.suggested, 0)
    }

    func testNothingClosesByItself() throws {
        let background = background(try defaults())
        background.start()
        for _ in 0..<40 {
            watch(background, days: 1)
            scan(background, [entry(10, "a"), entry(11, "b")])
        }
        XCTAssertEqual(background.tile.suggested, 2)
        background.stop()
        XCTAssertEqual(sent, [])
    }

    func testClosing() throws {
        let background = background(try defaults()), list = [entry(10, "a"), entry(11, "b")]
        background.start()
        scan(background, list)
        background.close([10], uptime: uptime)
        XCTAssertEqual(sent, ["quit 10"], "обычное «Завершить», не принудительное")
        XCTAssertTrue(background.isDue(uptime: uptime, isOpen: false))
        scan(background, list, windows: [10])
        XCTAssertEqual(background.rows.first?.status, .closing, "вопрос о несохранённом — тоже окно, но строка остаётся")
        background.close([10], uptime: uptime)
        XCTAssertEqual(sent.count, 1, "второй клик не шлёт вторую просьбу")
        pass(DockBackground.patience)
        scan(background, list, windows: [10])
        XCTAssertEqual(background.rows.first?.status, .stuck)
        background.note(front: (10, "a"), uptime: uptime)
        scan(background, list)
        XCTAssertEqual(background.rows.first?.status, .opened(daysAgo: 0), "человек к ней перешёл")
    }

    func testComesBack() throws {
        let background = background(try defaults())
        background.start()
        scan(background, [entry(10, "a"), entry(11, "b")])
        background.close([10, 11], uptime: uptime)
        pass(2)
        scan(background, [entry(11, "b")])
        XCTAssertEqual(background.rows.map(\.app.pid), [11])
        pass(2)
        scan(background, [entry(20, "a", launched: now)])
        XCTAssertEqual(background.rows.map(\.status), [.returned])
        pass(300)
        scan(background, [entry(20, "a", launched: start), entry(21, "b", launched: now)])
        XCTAssertEqual(background.rows.last?.status, .opened(daysAgo: 0), "запустили позже сами")
    }

    func testWatchedDays() throws {
        let background = background(try defaults())
        XCTAssertNil(background.watchedDays(of: 7))
        background.start()
        watch(background, days: 3.5)
        XCTAssertEqual(background.watchedDays(of: 7), 3)
        XCTAssertNil(background.watchedDays(of: 3))
        XCTAssertNil(background.watchedDays(of: 0))
    }

    // MARK: Настройки и панель

    func testSettings() throws {
        XCTAssertFalse(DockSettings().showsBackground, "по умолчанию выключено")
        XCTAssertEqual(DockSettings().backgroundDays, 7)
        settings.showsBackground = true
        settings.backgroundDays = 30
        settings.setKept(true, "a")
        settings.setKept(true, "a")
        XCTAssertEqual(settings.backgroundKept, ["a"])
        XCTAssertEqual(try JSONDecoder().decode(DockSettings.self, from: JSONEncoder().encode(settings)), settings)
        let odd = try JSONDecoder().decode(DockSettings.self, from: Data(#"{"backgroundDays":1,"backgroundKept":["a",2]}"#.utf8))
        XCTAssertEqual(odd.backgroundDays, 7, "незнакомый срок: не предлагаем раньше")
        XCTAssertEqual(odd.backgroundKept, ["a"])
    }

    private func state(_ placement: DockPlacement, trash: DockTrashState?, items: Int = 3, suggested: Int = 2) -> DockPanelState {
        var state = DockPanelState(displayID: 1, items: (0..<items).map { DockItem(pid: pid_t($0 + 1), name: "", windows: [], isActive: false) }, isCovered: false,
                                   placement: placement, trash: trash)
        state.background = DockBackgroundTile(apps: (1...6).map { app($0, "p\($0)") }, suggested: suggested)
        return state
    }

    func testTilePlace() {
        for placement in [DockPlacement.bottom, .left, .right] {
            for trash in [DockTrashState.empty, nil] {
                let state = state(placement, trash: trash)
                for shown in [3, 2] {
                    let size = NSHostingView(rootView: DockPanelView(state: state, fit: (44, shown), actions: DockPanelActions(icon: { _ in NSImage() }))).fittingSize
                    let panel = CGRect(origin: CGPoint(x: 100, y: 200), size: size)
                    var slots = (0..<shown).map(DockSlot.item) + [.background]
                    if trash != nil { slots.append(.trash) }
                    if shown < 3 { slots.append(.rest(shown)) }
                    for slot in slots {
                        let edge = DockMetrics.center(slot, iconSize: 44, state: state, panel: panel)
                        let inside = placement.isVertical ? CGPoint(x: panel.midX, y: edge.y) : CGPoint(x: edge.x, y: panel.midY)
                        XCTAssertEqual(DockMetrics.slot(at: inside, fit: (44, shown), state: state, panel: panel), slot, "\(placement) \(shown)")
                    }
                }
            }
        }
    }

    func testPanelStillFits() {
        for (placement, visible) in [(DockPlacement.bottom, CGRect(x: 0, y: 0, width: 900, height: 700)), (.left, CGRect(x: 0, y: 0, width: 1135, height: 760))] {
            for count in [1, 14, 40] {
                let state = state(placement, trash: .full, items: count), fit = DockMetrics.fit(state, visible: visible)
                let size = NSHostingView(rootView: DockPanelView(state: state, fit: fit, actions: DockPanelActions(icon: { _ in NSImage() }))).fittingSize
                XCTAssertLessThanOrEqual(placement.isVertical ? size.height : size.width, (placement.isVertical ? visible.height : visible.width) - 2 * DockMetrics.gap, "\(placement) \(count)")
            }
        }
    }

    // MARK: Список на экране

    func testCardClosesOutsideOnly() {
        let card = DockBackgroundCard(), model = DockBackgroundModel(rows: [DockBackgroundRow(app: app(5, "a"), status: .kept)])
        var done: (@MainActor () -> Void)?
        card.veil = DockVeil(isLive: { true }, hideFromViewers: { done = $0 })
        card.open(model, actions: DockBackgroundActions(icon: { _ in NSImage() }), on: 1, anchor: .zero, placement: .bottom,
                  visible: CGRect(x: 0, y: 0, width: 1000, height: 700), isOnTile: { false })
        XCTAssertEqual(card.alpha, 0, "зрителям трансляции не показываем")
        done?()
        XCTAssertEqual(card.alpha, 1)
        XCTAssertTrue(card.isOutside(nil, isOnTile: false))
        XCTAssertTrue(card.isOutside(DockPanel(), isOnTile: false), "клик по остальному Dock")
        XCTAssertFalse(card.isOutside(DockPanel(), isOnTile: true), "плитка закроет сама")
        card.close()
        XCTAssertNil(card.display)
        XCTAssertNil(card.model)
    }

    /// Программ много: список прокручивается, а не выходит за экран.
    func testLongListFits() {
        let rows = (0..<40).map { DockBackgroundRow(app: app($0, "p\($0)"), status: .unseen(days: 12), isSuggested: $0 < 20, memory: 95_000_000) }
        let view = NSHostingView(rootView: DockBackgroundView(model: DockBackgroundModel(rows: rows), actions: DockBackgroundActions(icon: { _ in NSImage() }), maxHeight: 400))
        XCTAssertLessThan(view.fittingSize.height, 560)
        XCTAssertGreaterThan(view.fittingSize.height, 400)
    }

    func testTexts() {
        let saved = MUL10n.language
        defer { MUL10n.language = saved }
        MUL10n.language = .uk
        XCTAssertEqual([2, 5, 21].map { DockBackgroundText.status(.opened(daysAgo: $0)) }, ["Не відкривали 2 дні", "Не відкривали 5 днів", "Не відкривали 21 день"])
        XCTAssertEqual(DockBackgroundText.status(.busy(6)), "Зайнята: процесор 6 %")
        MUL10n.language = .ru
        XCTAssertEqual([3, 11].map { DockBackgroundText.status(.unseen(days: $0)) }, ["Наблюдаем 3 дня, не открывали", "Наблюдаем 11 дней, не открывали"])
    }

    /// Снимки для проверки глазами: только с `MU_SNAPSHOTS=<папка>`.
    func testSnapshots() throws {
        guard let path = ProcessInfo.processInfo.environment["MU_SNAPSHOTS"], !path.isEmpty else { throw XCTSkip("нужна MU_SNAPSHOTS") }
        let saved = MUL10n.language, icon = NSWorkspace.shared.icon(for: .application)
        defer { MUL10n.language = saved }
        MUL10n.language = .uk
        func save(_ view: NSView, _ name: String) throws {
            for dark in [false, true] {
                view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                view.frame = CGRect(origin: .zero, size: view.fittingSize)
                view.layoutSubtreeIfNeeded()
                let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: image)
                try XCTUnwrap(image.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
        }
        func row(_ pid: pid_t, _ name: String, _ status: DockBackgroundRow.Status, _ isSuggested: Bool = false) -> DockBackgroundRow {
            DockBackgroundRow(app: app(pid, name), status: status, isSuggested: isSuggested, memory: 95_000_000)
        }
        let rows = [row(1, "Знімок Плюс", .opened(daysAgo: 23), true), row(2, "Перекладач", .unseen(days: 12), true), row(3, "Погода", .opened(daysAgo: 1)),
                    row(4, "Щит VPN", .kept), row(5, "Хмара Синк", .busy(6)), row(6, "Стрічка новин", .stuck), row(7, "Миша Про", .returned), row(8, "Нотатки", .closing)]
        let actions = DockBackgroundActions(icon: { _ in icon }), model = DockBackgroundModel(rows: rows)
        try save(NSHostingView(rootView: DockBackgroundView(model: model, actions: actions)), "dock-background-list")
        try save(NSHostingView(rootView: DockBackgroundView(model: DockBackgroundModel(rows: Array(rows[2...3]), watching: (3, 7)), actions: actions)), "dock-background-first")
        model.asks = [1, 2]
        try save(NSHostingView(rootView: DockBackgroundView(model: model, actions: actions)), "dock-background-ask")
        for placement in [DockPlacement.bottom, .left] {
            try save(NSHostingView(rootView: DockPanelView(state: state(placement, trash: .empty), fit: (44, 3), actions: DockPanelActions(icon: { _ in icon }))), "dock-background-tile-\(placement)")
        }
    }
}
