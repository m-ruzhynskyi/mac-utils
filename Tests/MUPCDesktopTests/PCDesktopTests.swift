import CoreGraphics
import XCTest
import MUCore
@testable import MUPCDesktop
@testable import MUPCStatus

/// MOON-6: разбор `vdd_settings.xml`, пресеты только из разрешений ПК, выбор монитора, «Отключиться»
/// (MU Link → Win+L → «может быть не заблокирован»). Moonlight подделан: ничего не запускается.
final class PCDesktopTests: XCTestCase {
    // MARK: - vdd_settings.xml и список вручную

    func testVDDXMLSampleAndVariants() {
        XCTAssertEqual(VDDSettings.parse(xml: Data(VDDSettings.sampleXML.utf8)),
                       [VDDResolution(width: 2560, height: 1664, hz: 60), VDDResolution(width: 1920, height: 1080, hz: 60)])
        // Без своей частоты — частоты из <global>, каждая; повторы — один раз; порядок — от большего.
        let xml = """
        <vdd_settings><global><g_refresh_rate>60</g_refresh_rate><g_refresh_rate>120</g_refresh_rate></global>
        <resolutions><resolution><width>1920</width><height>1080</height></resolution>
        <resolution><width>3840</width><height>2160</height><refresh_rate>30</refresh_rate></resolution>
        <resolution><width>1920</width><height>1080</height></resolution>
        <resolution><width>0</width><height>1080</height></resolution></resolutions></vdd_settings>
        """
        XCTAssertEqual(VDDSettings.parse(xml: Data(xml.utf8)).map(\.title), ["3840×2160 @ 30", "1920×1080 @ 120", "1920×1080 @ 60"])
        XCTAssertEqual(VDDSettings.parse(xml: Data("<vdd_settings><resolutions>".utf8)), [], "битый xml — пусто")
        // Вне пределов (xml придёт и с ПК) — пропускается.
        let wild = "<vdd_settings><resolutions><resolution><width>99999</width><height>1080</height><refresh_rate>60</refresh_rate></resolution><resolution><width>1920</width><height>1080</height><refresh_rate>999</refresh_rate></resolution><resolution><width>1280</width><height>720</height><refresh_rate>60</refresh_rate></resolution></resolutions></vdd_settings>"
        XCTAssertEqual(VDDSettings.parse(xml: Data(wild.utf8)), [VDDResolution(width: 1280, height: 720, hz: 60)])
        // Внешние сущности не подгружаются.
        let entity = "<!DOCTYPE x [<!ENTITY e SYSTEM \"file:///etc/passwd\">]><vdd_settings><resolutions><resolution><width>&e;</width><height>1</height></resolution></resolutions></vdd_settings>"
        XCTAssertEqual(VDDSettings.parse(xml: Data(entity.utf8)), [])
    }

    func testVDDManualList() {
        XCTAssertEqual(VDDSettings.parse(list: "2560x1664, 1920×1080 @ 60; 3840X2160@30Hz\n100x100, 1920x1080"),
                       [VDDResolution(width: 2560, height: 1664, hz: 60), VDDResolution(width: 1920, height: 1080, hz: 60),
                        VDDResolution(width: 3840, height: 2160, hz: 30)])
        XCTAssertEqual(VDDSettings.format(VDDResolution.defaults), "2560x1664@60, 1920x1080@60")
        XCTAssertEqual(VDDSettings.parse(list: VDDSettings.format(VDDResolution.defaults)), VDDResolution.defaults)
    }

    // MARK: - Монитор и разрешение

    private let air = DesktopScreen(id: 1, name: "Встроенный", frame: CGRect(x: 0, y: 0, width: 1280, height: 832), scale: 2, isBuiltin: true)
    private let ext = DesktopScreen(id: 2, name: "DELL", frame: CGRect(x: 1280, y: 0, width: 1920, height: 1080), scale: 1, isBuiltin: false)

    func testScreenChoice() {
        let both = [air, ext]
        XCTAssertEqual(DesktopLayout.pick(.cursor, screens: both, cursor: CGPoint(x: 2000, y: 500)), ext)
        XCTAssertEqual(DesktopLayout.pick(.builtin, screens: both, cursor: CGPoint(x: 2000, y: 500)), air)
        XCTAssertEqual(DesktopLayout.pick(.external, screens: both, cursor: CGPoint(x: 10, y: 10)), ext)
        XCTAssertEqual(DesktopLayout.pick(.external, screens: [air], cursor: .zero), air, "внешнего нет — встроенный")
        XCTAssertEqual(DesktopLayout.pick(.builtin, screens: [ext], cursor: .zero), ext, "крышка закрыта — где курсор")
        XCTAssertNil(DesktopLayout.pick(.cursor, screens: [], cursor: .zero))
        XCTAssertEqual(DesktopLayout.next(after: air, screens: both), ext)
        XCTAssertEqual(DesktopLayout.next(after: ext, screens: both), air)
        XCTAssertNil(DesktopLayout.next(after: air, screens: [air]), "один монитор — переносить некуда")
        XCTAssertEqual(DesktopLayout.screen(of: CGRect(x: 1200, y: 0, width: 800, height: 600), screens: both), ext, "где большая часть окна")
        XCTAssertNil(DesktopLayout.screen(of: CGRect(x: 9000, y: 0, width: 10, height: 10), screens: both))
    }

    /// Пока в пресете ничего не выбрано («по монитору»), берётся родное разрешение панели, а не масштабированное macOS.
    func testByMonitorUsesTheNativePanelResolution() {
        // MacBook с вырезом: экран 1710×1112 точек @2x — 3420×2224 пикселей, а панель — 2560×1664.
        let modes = [DesktopScreen.Mode(width: 3420, height: 2224, flags: 0), DesktopScreen.Mode(width: 2560, height: 1664, flags: 0x0200_0003),
                     DesktopScreen.Mode(width: 1710, height: 1112, flags: 0)]
        XCTAssertEqual(DesktopScreen.native(of: modes), CGSize(width: 2560, height: 1664))
        XCTAssertNil(DesktopScreen.native(of: [DesktopScreen.Mode(width: 1920, height: 1080, flags: 0), DesktopScreen.Mode(width: 6016, height: 3384, flags: 0)]),
                     "без пометки — не самый большой буфер HiDPI (Sidecar, виртуальный экран), а пиксели экрана")
        XCTAssertNil(DesktopScreen.native(of: []))
        let notch = DesktopScreen(id: 5, name: "Встроенный", frame: CGRect(x: 0, y: 0, width: 1710, height: 1112), scale: 2, isBuiltin: true,
                                  native: DesktopScreen.native(of: modes))
        let vdd = [VDDResolution(width: 3420, height: 2224, hz: 60), VDDResolution(width: 2560, height: 1664, hz: 60), VDDResolution(width: 1920, height: 1080, hz: 60)]
        XCTAssertEqual(DesktopLayout.fit(vdd, to: notch, native: true), VDDResolution(width: 2560, height: 1664, hz: 60),
                       "встроенный: родное, хоть масштабированное тоже в списке")
        XCTAssertEqual(DesktopLayout.fit(vdd, to: notch), VDDResolution(width: 3420, height: 2224, hz: 60), "Moonlight — как было, пиксели экрана")
        var unknown = notch
        unknown.native = nil
        XCTAssertEqual(DesktopLayout.fit(vdd, to: unknown, native: true), VDDResolution(width: 3420, height: 2224, hz: 60), "родное неизвестно — пиксели экрана")
        // Выбранное в пресете разрешение остаётся, монитор его не меняет.
        var chosen = DesktopPreset.defaults[0]
        chosen.resolution = VDDResolution(width: 1920, height: 1080)
        XCTAssertEqual(DesktopLayout.resolve(chosen, vdd: vdd, screen: notch, defaultMode: .fullscreen).width, 1920)
    }

    func testResolutionFitsMonitorAndPresetStaysInVDDList() {
        let vdd = VDDResolution.defaults
        XCTAssertEqual(DesktopLayout.fit(vdd, to: air), VDDResolution(width: 2560, height: 1664), "MacBook Air: точное совпадение")
        XCTAssertEqual(DesktopLayout.fit(vdd, to: ext), VDDResolution(width: 1920, height: 1080))
        let uhd = DesktopScreen(id: 3, name: "4K", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), scale: 2, isBuiltin: false)
        XCTAssertEqual(DesktopLayout.fit(vdd, to: uhd), VDDResolution(width: 1920, height: 1080), "16:9 — не больше монитора, самое крупное")
        let work = DesktopPreset.defaults[0]
        let onAir = DesktopLayout.resolve(work, vdd: vdd, screen: air, defaultMode: .fullscreen)
        XCTAssertEqual([onAir.width, onAir.height, onAir.fps, onAir.bitrate], [2560, 1664, 60, MoonlightPreset.autoBitrate], "«Работа» — битрейт «авто»")
        XCTAssertEqual(onAir.displayMode, .fullscreen)
        XCTAssertEqual(DesktopLayout.resolve(work, vdd: vdd, screen: ext, defaultMode: .borderless).width, 1920)
        // Разрешения нет в списке ПК — берётся подходящее монитору, не «мыло».
        var odd = work
        odd.resolution = VDDResolution(width: 1440, height: 900)
        XCTAssertEqual(DesktopLayout.resolve(odd, vdd: vdd, screen: air, defaultMode: .fullscreen).width, 2560)
        // К/с — не выше частоты разрешения.
        let slow = DesktopLayout.resolve(work, vdd: [VDDResolution(width: 3840, height: 2160, hz: 30)], screen: air, defaultMode: .windowed)
        XCTAssertEqual(slow.fps, 30)
        XCTAssertEqual(DesktopPreset.defaults[1].summary(defaultMode: .fullscreen), "1920×1080 · 30 к/с · 8 Мбит/с · окном")
        XCTAssertEqual(work.summary(defaultMode: .fullscreen), "По монитору · 60 к/с · авто · на весь экран")
        var own = work
        own.bitrate = 25_000
        XCTAssertEqual(own.summary(defaultMode: .fullscreen), "По монитору · 60 к/с · 25 Мбит/с · на весь экран")
    }

    /// Один раз: сохранённые до «авто» 25 000 (прежнее типовое) становятся «авто»; после этого 25 000 — выбор человека.
    func testOldDefaultBitrateBecomesAutoOnce() throws {
        let suite = "pcdesktop-bitrate-\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        var old = DesktopPreset.defaults
        old[0].bitrate = 25_000
        old[1].bitrate = 8000
        d.set(try JSONEncoder().encode(old), forKey: PCDesktopPrefs.presets)
        XCTAssertEqual(PCDesktopPrefs.presets(in: d).map(\.bitrate), [MoonlightPreset.autoBitrate, 8000, 20_000])
        var mine = PCDesktopPrefs.presets(in: d)
        mine[0].bitrate = 25_000
        PCDesktopPrefs.save(mine, in: d)
        XCTAssertEqual(PCDesktopPrefs.presets(in: d)[0].bitrate, 25_000, "введённое самим 25 000 не трогаем")
    }

    func testWindowTargetAndCoordinates() {
        XCTAssertEqual(MoonlightApp.target(for: CGRect(x: 0, y: 0, width: 800, height: 600), on: ext, mode: .borderless), ext.frame)
        XCTAssertEqual(MoonlightApp.target(for: CGRect(x: 0, y: 0, width: 800, height: 600), on: ext, mode: .windowed),
                       CGRect(x: 1280 + 560, y: 240, width: 800, height: 600))
        XCTAssertEqual(MoonlightApp.target(for: CGRect(x: 0, y: 0, width: 4000, height: 3000), on: air, mode: .windowed), air.frame)
        XCTAssertEqual(MoonlightApp.appKit(CGRect(x: 10, y: 0, width: 100, height: 50), mainHeight: 832), CGRect(x: 10, y: 782, width: 100, height: 50))
        XCTAssertEqual(MoonlightApp.ax(MoonlightApp.appKit(CGRect(x: 1, y: 2, width: 3, height: 4), mainHeight: 900), mainHeight: 900),
                       CGRect(x: 1, y: 2, width: 3, height: 4))
    }

    func testOverlayShowsAtTopEdgeAndHidesBelow() {
        let window = CGRect(x: 0, y: 0, width: 1280, height: 832)
        XCTAssertTrue(StreamOverlayRule.shouldShow(cursor: CGPoint(x: 640, y: 830), window: window, bar: nil, visible: false))
        XCTAssertFalse(StreamOverlayRule.shouldShow(cursor: CGPoint(x: 640, y: 700), window: window, bar: nil, visible: false))
        let bar = CGRect(x: 400, y: 780, width: 480, height: 52)
        XCTAssertTrue(StreamOverlayRule.shouldShow(cursor: CGPoint(x: 640, y: 760), window: window, bar: bar, visible: true), "чуть ниже плашки — ещё видна")
        XCTAssertFalse(StreamOverlayRule.shouldShow(cursor: CGPoint(x: 640, y: 600), window: window, bar: bar, visible: true))
        XCTAssertFalse(StreamOverlayRule.shouldShow(cursor: CGPoint(x: 5000, y: 830), window: window, bar: bar, visible: true))
        XCTAssertEqual(StreamBar.text(name: "Рабочий ПК", preset: MoonlightPreset(id: "w", name: "Работа", width: 2560, height: 1664, fps: 60, bitrate: 25_000),
                                      pingMs: 18), "Рабочий ПК · пресет 2560×1664 · пинг 18 мс")
        XCTAssertEqual(StreamBar.text(name: "ПК", preset: nil, pingMs: nil), "ПК")
    }

    // MARK: - Сессия с подделками

    @MainActor private final class FakeMoonlight: MoonlightControlling {
        var isRunning = false
        var isInstalled = true
        var launched: [[String]] = []
        var quits: [[String]] = []
        var activated = 0, terminated = 0
        /// Не закрывается по `terminate` (завис).
        var stubborn = false
        var frame: CGRect?
        /// Рамка для плашки (запасная — экран); nil — как окно.
        var overlay: CGRect?
        var placed: [(CGDirectDisplayID, MoonlightPreset.DisplayMode)] = []
        func activate() { activated += 1 }
        func launch(_ a: [String]) -> Bool { launched.append(a); return true }
        func quit(_ a: [String]) { quits.append(a); isRunning = false }
        func terminate() { terminated += 1; if !stubborn { isRunning = false } }
        func streamWindowFrame() -> CGRect? { frame }
        func overlayFrame() -> CGRect? { frame ?? overlay }
        func place(on s: DesktopScreen, mode: MoonlightPreset.DisplayMode) -> Bool { placed.append((s.id, mode)); frame = s.frame; return true }
    }

    @MainActor private final class FakeLocker: PCLocking {
        var result: PCLockResult?
        var calls = 0
        /// Какие ПК просили заблокировать (адрес ПК стрима).
        var hosts: [String] = []
        /// Эти адреса — не среди связанных по MU Link: nil, как у настоящего `LinkLocker`.
        var unknown: Set<String> = []
        func lockWithAck(host: String) async -> PCLockResult? {
            calls += 1; hosts.append(host)
            return unknown.contains(host) ? nil : result
        }
    }

    @MainActor private final class FakeKeys: PCStreamKeySending {
        var available = true
        var sent = 0
        func sendWinL() -> Bool { guard available else { return false }; sent += 1; return true }
    }

    private struct NoProbe: PCPortProbing { func probe(host: String, port: UInt16, timeout: TimeInterval) async -> Int? { 10 } }
    private struct NoTailscale: TailscaleReading { func status(address: String) async -> TailscaleStatus.Report? { nil } }

    @MainActor
    private func make(_ moonlight: FakeMoonlight, screens: [DesktopScreen]? = nil, trace: @escaping (String) -> Void = { _ in },
                      apps: [String] = ["Desktop", "Steam"], now: @escaping () -> Date = Date.init) -> (DesktopSession, PCStatusMonitor, UserDefaults) {
        let name = "pc-desktop-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        var prefs: [String: Any] = ["hosts.size": NSNumber(value: 1), "hosts.1.manualaddress": "100.101.102.103", "hosts.1.customname": "Рабочий ПК",
                                    "hosts.1.apps.size": NSNumber(value: apps.count)]
        for (i, app) in apps.enumerated() { prefs["hosts.1.apps.\(i + 1).name"] = app }
        let moonlightPrefs = prefs
        let monitor = PCStatusMonitor(probe: NoProbe(), tailscale: NoTailscale(), network: nil, moonlight: { moonlightPrefs[$0] }, defaults: d)
        let all = screens ?? [air, ext]
        let session = DesktopSession(monitor: monitor, moonlight: moonlight, defaults: d, screens: { all }, cursor: { CGPoint(x: 10, y: 10) },
                                     sleep: { _ in }, trace: trace, moonlightPrefs: { moonlightPrefs[$0] }, now: now)
        monitor.presetSource = { session.resolvedPresets() }
        return (session, monitor, d)
    }

    // MARK: - Встроенный стрим

    @MainActor private final class FakeBuiltin: BuiltinStreaming {
        var isAvailable = true
        var isActive = false
        var isRunning = false
        var isQueued = false
        var licensesFolder: URL? { URL(fileURLWithPath: "/tmp/licenses") }
        var sourceURL: URL? { URL(string: "https://example.com/source") }
        var starts = true
        var connects: [(String, MoonlightPreset, BuiltinOptions)] = []
        var shown = 0, disconnected = 0, winL = 0
        /// Как настоящая MU Stream: `connect` во время сеанса закрывает прежний, и его `ended` приходит в Mac Utils
        /// уже после нового `connect` (приложение зовёт `builtinEnded`).
        var lateEnded: (() -> Void)?
        func connect(host: String, preset: MoonlightPreset, options: BuiltinOptions) -> Bool {
            guard starts else { return false }
            let wasActive = isActive
            connects.append((host, preset, options))
            (isActive, isRunning) = (true, true)
            if wasActive, let lateEnded { Task { @MainActor in lateEnded() } }
            return true
        }
        func show() { shown += 1 }
        func disconnect() { disconnected += 1; isActive = false }
        func sendWinL() -> Bool { guard isActive else { return false }; winL += 1; return true }
    }

    /// Встроенный выбран, а сеанс уже кончился (или ещё не начался): «Отключиться» не идёт путём Moonlight — не закрывает
    /// ни Moonlight, открытый вручную, ни программу на ПК (review13 п. 3). Без MU Link — Win+L в сеанс MU Stream.
    @MainActor
    func testBuiltinDisconnectNeverTouchesMoonlight() async {
        let moonlight = FakeMoonlight(), builtin = FakeBuiltin()
        let (session, _, d) = make(moonlight)
        session.builtin = builtin
        d.set(DesktopOpener.builtin.rawValue, forKey: PCDesktopPrefs.opener)
        moonlight.isRunning = true  // открыт вручную, может — для другого ПК
        _ = await session.disconnect()
        XCTAssertTrue(moonlight.quits.isEmpty)
        XCTAssertEqual(moonlight.terminated, 0)
        XCTAssertEqual(builtin.disconnected, 0, "MU Stream не запущена — отключать нечего")

        // MU Stream запущена, сеанс уже кончился (ПК закрыл сам), окно осталось.
        builtin.isRunning = true
        _ = await session.disconnect()
        XCTAssertEqual(builtin.disconnected, 1)
        XCTAssertTrue(moonlight.quits.isEmpty)
        XCTAssertEqual(moonlight.terminated, 0)

        // Нет MU Link — Win+L в сеанс MU Stream, без подтверждения.
        XCTAssertEqual(session.open(), .launched("MU Stream «Работа» 2560×1664 · 60 · auto"))
        let lock = await session.disconnect()
        XCTAssertEqual(builtin.winL, 1)
        if case .unconfirmed(let why)? = lock {
            XCTAssertTrue(why.contains("Win+L передан в MU Stream"), why)
            XCTAssertFalse(why.contains("отправлено"), "MU Stream не подтверждает — не утверждать, что отправлено")
        } else { XCTFail("\(String(describing: lock))") }
        XCTAssertTrue(moonlight.quits.isEmpty)
        XCTAssertEqual(moonlight.activated, 0, "Moonlight вперёд не выводится")
        // ПК пропал — Moonlight, открытый не нами, не трогаем.
        session.pcGone()
        XCTAssertEqual(moonlight.terminated, 0)
    }

    /// Подключение ждёт выхода прежней MU Stream: сказать об этом сразу и на повторное нажатие, а не молчать (review14 D).
    @MainActor
    func testQueuedBuiltinConnectIsNotSilent() {
        let moonlight = FakeMoonlight(), builtin = FakeBuiltin()
        let (session, monitor, d) = make(moonlight)
        session.builtin = builtin
        d.set(DesktopOpener.builtin.rawValue, forKey: PCDesktopPrefs.opener)
        var said: [String] = []
        session.notify = { title, _ in said.append(title) }
        builtin.isQueued = true
        if case .launched = session.open(monitor.presets[0]) {} else { XCTFail("подключение принято") }
        XCTAssertEqual(said, ["MU Stream закрывает прежний сеанс"])
        XCTAssertEqual(session.open(monitor.presets[0]), .broughtToFront)
        XCTAssertEqual(said.count, 2, "повторное нажатие — снова сказать, чего ждём")
        XCTAssertEqual(builtin.shown, 0, "окна ещё нет — show некому")
        builtin.isQueued = false
        XCTAssertEqual(session.open(monitor.presets[0]), .broughtToFront)
        XCTAssertEqual(builtin.shown, 1)
        XCTAssertEqual(said.count, 2)
    }

    /// «По монитору» для встроенного — родное разрешение панели, для Moonlight — как было.
    @MainActor
    func testByMonitorNativeOnlyForBuiltin() {
        let notch = DesktopScreen(id: 5, name: "Встроенный", frame: CGRect(x: 0, y: 0, width: 1710, height: 1112), scale: 2, isBuiltin: true,
                                  native: CGSize(width: 2560, height: 1664))
        let moonlight = FakeMoonlight(), builtin = FakeBuiltin()
        let (session, _, d) = make(moonlight, screens: [notch])
        session.builtin = builtin
        d.set("3420x2224@60, 2560x1664@60, 1920x1080@60", forKey: PCDesktopPrefs.vddList)
        XCTAssertEqual(session.resolvedPresets()[0].width, 3420, "Moonlight — пиксели экрана")
        d.set(DesktopOpener.builtin.rawValue, forKey: PCDesktopPrefs.opener)
        XCTAssertEqual(session.resolvedPresets()[0].width, 2560, "встроенный — родное")
    }

    /// После обновления — как раньше, Moonlight; «Встроенный» — только если выбран и компонент есть в сборке.
    @MainActor
    func testOpenerDefaultsToMoonlight() {
        let moonlight = FakeMoonlight(), builtin = FakeBuiltin()
        let (session, _, d) = make(moonlight)
        session.builtin = builtin
        XCTAssertEqual(PCDesktopPrefs.opener(in: d), .moonlight)
        XCTAssertEqual(PCDesktopPrefs.builtinOptions(in: d), BuiltinOptions(codec: .auto, yuv444: false))
        for keep in [true, false] {
            d.set(keep, forKey: PCDesktopPrefs.keepScale)
            XCTAssertEqual(PCDesktopPrefs.builtinOptions(in: d).keepScale, keep)
        }
        XCTAssertNil(session.usesBuiltin)
        if case .launched = session.open() {} else { XCTFail("Moonlight") }
        XCTAssertEqual(moonlight.launched.count, 1)
        XCTAssertTrue(builtin.connects.isEmpty)

        d.set(DesktopOpener.builtin.rawValue, forKey: PCDesktopPrefs.opener)
        builtin.isAvailable = false
        XCTAssertNil(session.usesBuiltin, "компонента нет в сборке — Moonlight")
        builtin.isAvailable = true
        XCTAssertTrue(session.usesBuiltin === builtin)
    }

    /// Встроенный: подключение с пресетом и кодеком, повтор — вперёд, другой пресет — переподключение,
    /// «Отключиться» — сначала блокировка, потом `disconnect` компонента; Moonlight не трогается.
    @MainActor
    func testBuiltinOpenAndDisconnect() async {
        let moonlight = FakeMoonlight(), builtin = FakeBuiltin(), locker = FakeLocker()
        var lines: [String] = []
        let (session, monitor, d) = make(moonlight, trace: { lines.append($0) })
        session.builtin = builtin
        session.locker = locker
        locker.result = .confirmed
        d.set(DesktopOpener.builtin.rawValue, forKey: PCDesktopPrefs.opener)
        d.set("hevc", forKey: PCDesktopPrefs.codec)
        d.set(true, forKey: PCDesktopPrefs.yuv444)

        XCTAssertEqual(session.open(), .launched("MU Stream «Работа» 2560×1664 · 60 · hevc · 4:4:4"))
        XCTAssertEqual(builtin.connects.count, 1)
        XCTAssertEqual(builtin.connects[0].0, "100.101.102.103")
        XCTAssertEqual(builtin.connects[0].2, BuiltinOptions(codec: .hevc, yuv444: true))
        XCTAssertEqual(session.activePreset?.name, "Работа")
        XCTAssertTrue(moonlight.launched.isEmpty, "Moonlight не запускается")
        XCTAssertFalse(lines.joined().contains("100.101.102.103"), "адрес ПК не попадает в общий журнал")

        XCTAssertEqual(session.open(), .broughtToFront, "сочетание при открытом — вперёд")
        XCTAssertEqual(session.open(monitor.presets[0]), .broughtToFront, "тот же пресет — вперёд")
        XCTAssertEqual(builtin.shown, 2)
        builtin.lateEnded = { session.builtinEnded() }
        if case .launched = session.open(monitor.presets[1]) {} else { XCTFail("другой пресет — переподключение") }
        XCTAssertEqual(builtin.connects.count, 2)
        XCTAssertEqual(builtin.connects[1].1.name, "Слабый интернет")
        await Task.yield()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(session.activePreset?.name, "Слабый интернет", "ended прежнего сеанса не сбрасывает новый пресет")
        XCTAssertEqual(session.open(monitor.presets[1]), .broughtToFront, "тот же пресет ещё раз — вперёд, без переподключения")
        XCTAssertEqual(builtin.connects.count, 2)

        let lock = await session.disconnect()
        XCTAssertEqual(lock, .confirmed)
        XCTAssertEqual(locker.calls, 1, "сначала блокировка Windows")
        XCTAssertEqual(builtin.disconnected, 1)
        XCTAssertTrue(moonlight.quits.isEmpty, "Moonlight quit не нужен")
        session.builtinEnded()
        XCTAssertNil(session.activePreset)

        // Компонент не запустился — тост, без Moonlight.
        var notes: [String] = []
        session.notify = { title, _ in notes.append(title) }
        builtin.starts = false
        XCTAssertEqual(session.open(), .failed)
        XCTAssertEqual(notes, ["Не удалось открыть встроенный стрим"])
        XCTAssertTrue(moonlight.launched.isEmpty)
    }

    @MainActor
    func testOpenLaunchesWithPresetForCursorMonitorOrBringsToFront() async {
        let moonlight = FakeMoonlight()
        let (session, monitor, _) = make(moonlight)
        XCTAssertEqual(monitor.presets.map(\.name), ["Работа", "Слабый интернет", "Внешний монитор"], "вкладка «ПК» — пресеты рабочего стола")
        let result = session.open()
        XCTAssertEqual(result, .launched("open -n -a Moonlight --args stream 100.101.102.103 Desktop --resolution 2560x1664 --fps 60 --display-mode fullscreen"), "«авто» — битрейт выбирает Moonlight")
        XCTAssertEqual(session.activePreset?.name, "Работа")
        moonlight.isRunning = true
        XCTAssertEqual(session.open(), .broughtToFront)
        XCTAssertEqual(moonlight.activated, 1)
        XCTAssertEqual(moonlight.launched.count, 1, "уже открыт — второй раз не запускается")
        // Окно стрима появилось на внешнем — переносим на монитор курсора (встроенный).
        moonlight.frame = ext.frame
        await session.placeWhenReady(on: air, mode: .fullscreen)
        XCTAssertEqual(moonlight.placed.first?.0, air.id)
        XCTAssertTrue(session.moveToNextScreen())
        XCTAssertEqual(moonlight.placed.last?.0, ext.id)
        moonlight.isInstalled = false
        moonlight.isRunning = false
        var said: [String] = []
        session.notify = { title, _ in said.append(title) }
        XCTAssertEqual(session.open(), .notInstalled)
        XCTAssertEqual(said, ["Moonlight не установлен"])
    }

    @MainActor
    func testDisconnectLocksViaLinkFirstThenQuits() async {
        let moonlight = FakeMoonlight()
        moonlight.isRunning = true
        let (session, _, _) = make(moonlight)
        let locker = FakeLocker(), keys = FakeKeys()
        session.locker = locker
        session.keySender = keys
        var said: [String] = []
        session.notify = { title, _ in said.append(title) }

        locker.result = .confirmed
        let r1 = await session.disconnect()
        XCTAssertEqual(r1, .confirmed)
        XCTAssertEqual(keys.sent, 0, "MU Link подтвердил — Win+L не нужен")
        XCTAssertEqual(moonlight.quits, [["quit", "100.101.102.103"]])
        XCTAssertEqual(said, [], "подтверждено — без предупреждения")

        // MU Link не на связи — Win+L в стрим, подтверждения нет.
        moonlight.isRunning = true
        locker.result = nil
        PCAppName.reset() // имя ПК-приложения неизвестно — запасное «MU Station»
        let r2 = await session.disconnect()
        XCTAssertEqual(r2, .unconfirmed("Нет связи с MU Station — отправлено Win+L в стрим, подтверждения нет"))
        XCTAssertEqual(keys.sent, 1)
        XCTAssertEqual(said, ["ПК может быть не заблокирован"])

        // Ни MU Link, ни запасного пути (до #231).
        moonlight.isRunning = true
        keys.available = false
        let r3 = await session.disconnect()
        XCTAssertEqual(r3, .unavailable)
        XCTAssertEqual(said.last, "ПК может быть не заблокирован")
        XCTAssertEqual(moonlight.quits.count, 3, "стрим закрывается в любом случае")

        // ПК не ответил за 3 с — тоже без подтверждения.
        moonlight.isRunning = true
        locker.result = .unconfirmed("ПК не подтвердил за 3 с")
        keys.available = false
        let r4 = await session.disconnect()
        XCTAssertEqual(r4, .unconfirmed("ПК не подтвердил за 3 с"))
    }

    @MainActor
    func testDisconnectWithoutLockSettingAndHungStream() async {
        let moonlight = FakeMoonlight()
        moonlight.isRunning = true
        let (session, _, d) = make(moonlight)
        let locker = FakeLocker()
        session.locker = locker
        d.set(false, forKey: PCDesktopPrefs.lockOnDisconnect)
        let r = await session.disconnect()
        XCTAssertNil(r)
        XCTAssertEqual(locker.calls, 0, "блокировка выключена в настройках")
        XCTAssertEqual(moonlight.quits.count, 1)

        // Moonlight открыт не нами (список хостов, другой ПК) — «пропал» его не закрывает.
        moonlight.isRunning = true
        session.pcGone()
        XCTAssertEqual(moonlight.terminated, 0, "не наш стрим — не трогаем")
        moonlight.isRunning = false
        session.open()
        moonlight.isRunning = true
        session.pcGone()
        XCTAssertEqual(moonlight.terminated, 1, "ПК пропал — зависший стрим «Рабочего стола ПК» закрыт")
        moonlight.isRunning = false
        session.open()
        moonlight.isRunning = true
        d.set(false, forKey: PCDesktopPrefs.closeHung)
        session.pcGone()
        XCTAssertEqual(moonlight.terminated, 1, "настройка выключена — не трогаем")
        // Moonlight закрыли — стрима больше нет.
        moonlight.isRunning = false
        session.moonlightClosed()
        XCTAssertNil(session.activePreset)
    }

    @MainActor
    func testScreensChangedMovesLostWindowToBuiltin() {
        let moonlight = FakeMoonlight()
        moonlight.isRunning = true
        moonlight.frame = ext.frame
        let (session, _, _) = make(moonlight, screens: [air])
        session.screensChanged()
        XCTAssertEqual(moonlight.placed.first?.0, air.id, "внешний отключили — окно на встроенный")
    }

    func testStreamWindowFromWindowServerListWithoutAX() {
        func w(_ pid: Int, _ layer: Int, _ x: Int, _ y: Int, _ width: Int, _ height: Int, onscreen: Bool = true) -> [String: Any] {
            var d: [String: Any] = [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
                                    kCGWindowBounds as String: ["X": x, "Y": y, "Width": width, "Height": height]]
            if onscreen { d[kCGWindowIsOnscreen as String] = true }  // ключа нет — окна нет на экране
            return d
        }
        // Полноэкранный стрим: одно окно слоя 25 размером с экран (как в журнале 28.11) — это стрим.
        XCTAssertEqual(MoonlightApp.largestWindow(of: [42], list: [w(42, 25, 0, 0, 1710, 1112)]), CGRect(x: 0, y: 0, width: 1710, height: 1112))
        // Окно чужого процесса — не считается.
        XCTAssertNil(MoonlightApp.largestWindow(of: [42], list: [w(7, 0, 0, 0, 2000, 2000)]))
        // Спрятанное окно Qt «Подключение…» (слой 0) + стрим слоя 25 на экране → стрим.
        let qtHidden = [w(42, 0, 100, 100, 1000, 650, onscreen: false), w(42, 25, 0, 0, 1710, 1112)]
        XCTAssertEqual(MoonlightApp.largestWindow(of: [42], list: qtHidden), CGRect(x: 0, y: 0, width: 1710, height: 1112))
        // На экране — самое большое из видимых (любой слой); мелкие (< 100 pt) не в счёт; спрятанное большое не перебивает.
        let mixed = [w(42, 0, 0, 0, 400, 300), w(42, 0, 100, 50, 1280, 800), w(42, 25, 0, 0, 3000, 3000, onscreen: false),
                     w(42, 0, 0, 0, 50, 50), w(7, 0, 0, 0, 2000, 2000)]
        XCTAssertEqual(MoonlightApp.largestWindow(of: [42], list: mixed), CGRect(x: 100, y: 50, width: 1280, height: 800))
        // На экране ничего (стрим в другом Space) — самое большое из всех.
        XCTAssertEqual(MoonlightApp.largestWindow(of: [42], list: [w(42, 0, 0, 0, 800, 600, onscreen: false), w(42, 25, 0, 0, 1710, 1112, onscreen: false)]),
                       CGRect(x: 0, y: 0, width: 1710, height: 1112))
        XCTAssertEqual(MoonlightApp.largestWindow(of: [42, 43], list: [w(43, 3, 0, 0, 800, 600)]), CGRect(x: 0, y: 0, width: 800, height: 600),
                       "второй процесс Moonlight тоже свой")
        // Окон нет, а Moonlight впереди — экран, на котором он; не впереди — окна нет.
        let screen = CGRect(x: 0, y: 0, width: 1710, height: 1112)
        XCTAssertEqual(MoonlightApp.streamFrame(window: nil, moonlightFront: true, screenUnderMouse: screen), screen)
        XCTAssertNil(MoonlightApp.streamFrame(window: nil, moonlightFront: false, screenUnderMouse: screen))
        XCTAssertEqual(MoonlightApp.streamFrame(window: CGRect(x: 1, y: 2, width: 300, height: 200), moonlightFront: true, screenUnderMouse: screen),
                       CGRect(x: 1, y: 2, width: 300, height: 200))
    }

    /// Б: `placeWhenReady` ждёт настоящее окно — запасная рамка экрана (Moonlight впереди, окна нет) ему не годится.
    @MainActor
    func testPlaceWaitsForRealWindow() async {
        let moonlight = FakeMoonlight()
        moonlight.isRunning = true
        moonlight.overlay = air.frame   // плашке — экран, а окна ещё нет
        var sleeps = 0
        let name = "pc-desktop-wait-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        let prefs: [String: Any] = ["hosts.size": NSNumber(value: 1), "hosts.1.manualaddress": "100.101.102.103"]
        let monitor = PCStatusMonitor(probe: NoProbe(), tailscale: NoTailscale(), network: nil, moonlight: { prefs[$0] }, defaults: d)
        let session = DesktopSession(monitor: monitor, moonlight: moonlight, defaults: d, screens: { [self.air, self.ext] }, cursor: { .zero },
                                     sleep: { _ in
                                         sleeps += 1
                                         XCTAssertTrue(moonlight.placed.isEmpty, "пока окна нет — не переносим")
                                         if sleeps == 3 { moonlight.frame = self.air.frame }   // окно стрима появилось на встроенном
                                     })
        await session.placeWhenReady(on: ext, mode: .fullscreen)
        XCTAssertEqual(sleeps, 3, "ждали настоящее окно")
        XCTAssertEqual(moonlight.placed.map(\.0), [ext.id], "появилось не там — перенесли на внешний")
    }

    @MainActor
    func testBadPresetHasItsOwnText() {
        let moonlight = FakeMoonlight()
        let (session, _, _) = make(moonlight)
        var said: [String] = []
        session.notify = { title, _ in said.append(title) }
        var list = session.presets
        list[0].bitrate = 100
        session.savePresets(list)
        XCTAssertEqual(session.open(), .badPreset)
        XCTAssertEqual(said, ["Пресет «Работа» не подходит"], "адрес есть — не «Адрес ПК не задан»")
        XCTAssertTrue(moonlight.launched.isEmpty)
    }

    @MainActor
    func testPresetsSaveAndSelfTest() {
        let moonlight = FakeMoonlight()
        let (session, monitor, d) = make(moonlight)
        var list = session.presets
        list[0].bitrate = 30_000
        session.savePresets(list)
        XCTAssertEqual(PCDesktopPrefs.presets(in: d)[0].bitrate, 30_000)
        XCTAssertEqual(monitor.selectedPreset.bitrate, 30_000)
        let lines = PCDesktopSelfTest.run(session: session, monitor: monitor, screens: [air, ext]) { _ in }
        XCTAssertEqual(lines.first, "пример vdd_settings.xml: 2560×1664 @ 60, 1920×1080 @ 60")
        XCTAssertTrue(lines.contains { $0.hasPrefix("«Работа», Moonlight не запущен: open -n -a Moonlight --args stream 100.101.102.103 Desktop --resolution 2560x1664") })
        XCTAssertTrue(lines.contains("«Отключиться»: блокировка (MU Link, ack 3 с) → Moonlight quit 100.101.102.103 — не запускаю"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("«Работа», Moonlight уже запущен: открыт Mac Utils с «Работа» — только вперёд; с другим пресетом — закрыть (ждать ≤ 5 с) → open -n -a Moonlight --args stream") })
        XCTAssertTrue(lines.contains("приложение «Desktop» в Moonlight: есть"))
        XCTAssertTrue(lines.contains("Moonlight сейчас: не запущен"))
        XCTAssertTrue(moonlight.launched.isEmpty && moonlight.quits.isEmpty && moonlight.terminated == 0, "самопроверка ничего не запускает")
    }

    // MARK: - Тест 321925a: одно нажатие — сразу подключение с пресетом

    /// Ревью #239, п. 1: Moonlight, открытый не Mac Utils, по кнопке не закрывается молча — вопрос; сочетание — только вперёд.
    @MainActor
    func testForeignMoonlightAsksInsteadOfClosing() async {
        let moonlight = FakeMoonlight()
        moonlight.isRunning = true   // открыт вручную (или стрим остался после перезапуска Mac Utils)
        var traced: [String] = []
        let (session, _, _) = make(moonlight, trace: { traced.append($0) })
        var questions: [DesktopSession.ReconnectQuestion] = []
        session.ask = { questions.append($0) }
        let work = session.resolvedPresets()[0]

        // ⌃⌥⌘W и пункт в ⌥Tab (без пресета) — только вперёд, без перезапуска и без вопроса.
        XCTAssertEqual(session.open(), .broughtToFront)
        XCTAssertEqual(session.open(work, source: .shortcut), .broughtToFront)
        XCTAssertEqual(moonlight.activated, 2)
        XCTAssertEqual(moonlight.terminated, 0, "возврат в стрим его не рвёт")
        XCTAssertTrue(questions.isEmpty)

        // Кнопка или чип — вопрос в окне Mac Utils, ничего не закрыто.
        XCTAssertEqual(session.open(work), .asked)
        XCTAssertEqual(moonlight.terminated, 0)
        XCTAssertTrue(moonlight.launched.isEmpty)
        XCTAssertEqual(questions.count, 1)
        XCTAssertEqual(questions[0].title, "Moonlight уже открыт")
        XCTAssertEqual(questions[0].detail, "Переподключить с пресетом «Работа · 2560×1664 · 60»? Текущий стрим закроется.")

        // «Только показать» — вперёд, стрим не тронут.
        questions[0].showOnly()
        XCTAssertEqual(moonlight.activated, 3)
        XCTAssertEqual(moonlight.terminated, 0)
        XCTAssertTrue(moonlight.launched.isEmpty)

        // «Переподключить» — закрыть и открыть с пресетом.
        XCTAssertEqual(session.open(work), .asked)
        questions[1].reconnect()
        await session.relaunchTask?.value
        XCTAssertEqual(moonlight.terminated, 1)
        XCTAssertEqual(moonlight.launched.count, 1)
        XCTAssertEqual(Array(moonlight.launched[0].prefix(5)), ["-n", "-a", "Moonlight", "--args", "stream"], "-n: иначе --args не дойдут")
        XCTAssertEqual(session.activePreset, work)
        XCTAssertFalse(traced.contains { $0.contains("100.101.102.103") }, "адрес не попадает в public-журнал")

        // Спросить негде (тост не подключён) — только вперёд.
        let other = FakeMoonlight()
        other.isRunning = true
        let (quiet, _, _) = make(other)
        XCTAssertEqual(quiet.open(work), .broughtToFront)
        XCTAssertEqual(other.terminated, 0)
    }

    /// Moonlight открыла сама Mac Utils с другим пресетом — перезапуск без вопроса; тот же пресет — вперёд.
    @MainActor
    func testOwnStreamWithOtherPresetRelaunchesWithoutAsking() async {
        let moonlight = FakeMoonlight()
        var traced: [String] = []
        let (session, monitor, _) = make(moonlight, trace: { traced.append($0) })
        var asked = 0
        session.ask = { _ in asked += 1 }
        let work = session.resolvedPresets()[0]
        guard case .launched(let line) = session.open(work) else { return XCTFail() }
        XCTAssertTrue(line.hasPrefix("open -n -a Moonlight --args stream 100.101.102.103 Desktop --resolution 2560x1664 --fps 60"))
        moonlight.isRunning = true
        XCTAssertEqual(session.open(work), .broughtToFront)
        XCTAssertEqual(moonlight.launched.count, 1)

        let weak = monitor.presets.first { $0.name == "Слабый интернет" }!
        guard case .relaunched = session.open(weak) else { return XCTFail("свой стрим с другим пресетом — перезапуск") }
        XCTAssertEqual(session.open(weak), .busy, "во время перезапуска повтор пропускается")
        await session.relaunchTask?.value
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(moonlight.terminated, 1)
        XCTAssertEqual(moonlight.launched.count, 2)
        XCTAssertTrue(moonlight.launched[1].contains("\(weak.width)x\(weak.height)"))
        XCTAssertEqual(session.activePreset?.name, "Слабый интернет")
        XCTAssertTrue(traced.contains { $0.hasPrefix("Moonlight открыт Mac Utils со стримом «Работа» 2560×1664 — переподключаю с «Слабый интернет»: open -n -a Moonlight --args stream '<ПК>' Desktop") }, "\(traced)")
    }

    /// Ревью #239, п. 2: двойное нажатие — один `open -n`, пока Moonlight не появился среди запущенных (≤ 10 с).
    @MainActor
    func testDoublePressLaunchesOnce() {
        let moonlight = FakeMoonlight()
        var clock = Date(timeIntervalSince1970: 1_000)
        let (session, _, _) = make(moonlight, now: { clock })
        guard case .launched = session.open() else { return XCTFail() }
        XCTAssertEqual(session.open(), .busy)
        XCTAssertEqual(session.open(session.resolvedPresets()[1]), .busy, "и чип другого пресета тоже ждёт")
        XCTAssertEqual(moonlight.launched.count, 1, "второй Moonlight не запускается")
        // Moonlight появился — дальше как обычно: вперёд.
        moonlight.isRunning = true
        XCTAssertEqual(session.open(), .broughtToFront)
        // Не появился за 10 с (open не сработал) — следующее нажатие снова запускает.
        moonlight.isRunning = false
        session.moonlightClosed()
        guard case .launched = session.open() else { return XCTFail() }
        XCTAssertEqual(session.open(), .busy)
        clock += DesktopSession.startingTimeout + 1
        guard case .launched = session.open() else { return XCTFail("время вышло — можно снова") }
        XCTAssertEqual(moonlight.launched.count, 3)
    }

    /// Ревью #239, п. 7: Moonlight не закрылся за 5 с — второй рядом с зависшим, и об этом тост.
    @MainActor
    func testStuckMoonlightStillGetsNewInstanceAfterTimeout() async {
        let moonlight = FakeMoonlight()
        var traced: [String] = [], said: [String] = []
        let (session, monitor, _) = make(moonlight, trace: { traced.append($0) })
        session.notify = { title, _ in said.append(title) }
        _ = session.open(session.resolvedPresets()[0])
        moonlight.isRunning = true
        moonlight.stubborn = true
        guard case .relaunched = session.open(monitor.presets[1]) else { return XCTFail() }
        await session.relaunchTask?.value
        XCTAssertEqual(moonlight.launched.count, 2, "не закрылся — всё равно новый экземпляр с аргументами")
        XCTAssertTrue(traced.contains("Moonlight не закрылся за 5 с — открываю новый экземпляр (open -n)"))
        XCTAssertEqual(said, ["Moonlight не закрылся"])
    }

    @MainActor
    func testMissingDesktopAppIsReported() {
        let moonlight = FakeMoonlight()
        var traced: [String] = []
        let (session, monitor, _) = make(moonlight, trace: { traced.append($0) }, apps: ["Steam Big Picture"])
        XCTAssertEqual(session.desktopAppKnown, false)
        guard case .launched = session.open() else { return XCTFail("запуск всё равно идёт — Moonlight сам скажет") }
        XCTAssertTrue(traced.contains { $0.hasPrefix("в Moonlight нет приложения «Desktop»") })
        let lines = PCDesktopSelfTest.run(session: session, monitor: monitor, screens: [air, ext]) { _ in }
        XCTAssertTrue(lines.contains("приложение «Desktop» в Moonlight: нет — Moonlight не найдёт его на ПК"))
    }

    func testLaunchHelpers() {
        XCTAssertEqual(DesktopLaunch.arguments(["-a", "Moonlight"]), ["-n", "-a", "Moonlight"])
        XCTAssertEqual(DesktopLaunch.arguments(["-n", "-a", "Moonlight"]), ["-n", "-a", "Moonlight"])
        XCTAssertEqual(DesktopLaunch.redacted(["-n", "--args", "stream", "pc.lan", "Desktop"], host: " pc.lan "), "open -n --args stream '<ПК>' Desktop")
        let p = MoonlightPreset(id: "w", name: "Работа", width: 2560, height: 1664, fps: 60, bitrate: 25_000)
        var q = p; q.fps = 30
        XCTAssertEqual(DesktopLaunch.plan(running: false, active: p, wanted: p), .launch)
        XCTAssertEqual(DesktopLaunch.plan(running: true, active: p, wanted: p), .bringToFront)
        XCTAssertEqual(DesktopLaunch.plan(running: true, active: p, wanted: q), .relaunch, "тот же пресет с другой частотой — перезапуск")
        XCTAssertEqual(DesktopLaunch.plan(running: true, active: nil, wanted: p), .relaunch)
        XCTAssertEqual(DesktopLaunch.hasApp("Desktop", in: ["desktop"]), true, "Moonlight сравнивает без регистра")
        XCTAssertNil(DesktopLaunch.hasApp("Desktop", in: []))
        let prefs: [String: Any] = ["hosts.size": NSNumber(value: 2), "hosts.1.apps.size": NSNumber(value: 1), "hosts.1.apps.1.name": "Desktop",
                                    "hosts.2.apps.size": NSNumber(value: 1), "hosts.2.apps.1.name": "Steam"]
        var asked: [String] = []
        XCTAssertEqual(DesktopLaunch.appNames(read: { asked.append($0); return prefs[$0] }), ["Desktop", "Steam"])
        XCTAssertTrue(asked.allSatisfy { $0 == "hosts.size" || $0.hasSuffix(".apps.size") || $0.hasSuffix(".name") }, "только разрешённые ключи: \(asked)")
    }
}

// MARK: - «Рабочий стол» в строке каждого ПК (pc-row-desk-1221)

extension PCDesktopTests {
    private var ptah: PCTarget { PCTarget(host: "100.64.0.7", name: "ptah", source: .link) }

    /// Другой ПК из вкладки «ПК»: Moonlight по его адресу; тот же пресет того же ПК — вперёд, основной ПК с тем же
    /// пресетом — переподключение (это другой стрим); `quit` — тому ПК, чей стрим открыт; «ПК пропал» основного его не закрывает.
    @MainActor
    func testOtherPCOpensMoonlightByItsAddress() async {
        let moonlight = FakeMoonlight()
        let (session, monitor, _) = make(moonlight)
        let work = monitor.presets[0]
        XCTAssertEqual(session.open(work, pc: ptah),
                       .launched("open -n -a Moonlight --args stream 100.64.0.7 Desktop --resolution 2560x1664 --fps 60 --display-mode fullscreen"))
        XCTAssertEqual(session.activeTarget, ptah)
        XCTAssertFalse(session.activeIsMain)
        moonlight.isRunning = true
        XCTAssertEqual(session.open(work, pc: ptah), .broughtToFront, "тот же ПК и пресет — только вперёд")
        XCTAssertEqual(session.open(), .broughtToFront, "⌃⌥⌘W при открытом стриме — только вперёд, как раньше")
        XCTAssertEqual(moonlight.launched.count, 1)

        session.pcGone()
        XCTAssertEqual(moonlight.terminated, 0, "пропал основной ПК — стрим ptah не закрываем")

        if case .relaunched = session.open(work) {} else { XCTFail("основной ПК с тем же пресетом — переподключение") }
        await session.relaunchTask?.value
        XCTAssertEqual(moonlight.launched.last?[5], "100.101.102.103", "основной ПК — по адресу монитора")
        XCTAssertEqual(session.activeTarget?.host, "100.101.102.103")
        XCTAssertTrue(session.activeIsMain)

        // Снова ptah (Moonlight открыт Mac Utils для основного — переподключение) и «Отключиться»: `quit` уходит ему.
        moonlight.isRunning = true
        if case .relaunched = session.open(work, pc: ptah) {} else { XCTFail("ptah при стриме основного — переподключение") }
        await session.relaunchTask?.value
        XCTAssertEqual(session.activeTarget, ptah)
        moonlight.isRunning = true
        session.locker = nil
        _ = await session.disconnect()
        XCTAssertEqual(moonlight.quits.last, ["quit", "100.64.0.7"])
        XCTAssertNil(session.activeTarget, "стрима нет — ПК стрима тоже")
    }

    /// Встроенный выбран: MU Stream по адресу ПК из строки (связывание с этим ПК — её дело, PIN — только впервые);
    /// тот же пресет у основного ПК — новое подключение, а не «вперёд».
    @MainActor
    func testOtherPCOpensBuiltinByItsAddress() {
        let moonlight = FakeMoonlight(), builtin = FakeBuiltin()
        let (session, monitor, d) = make(moonlight)
        session.builtin = builtin
        d.set(DesktopOpener.builtin.rawValue, forKey: PCDesktopPrefs.opener)
        let work = monitor.presets[0]
        if case .launched = session.open(work, pc: ptah) {} else { XCTFail("ptah — запуск MU Stream") }
        XCTAssertEqual(builtin.connects.map(\.0), ["100.64.0.7"])
        XCTAssertEqual(session.open(work, pc: ptah), .broughtToFront)
        XCTAssertEqual(builtin.shown, 1)
        if case .launched = session.open(work) {} else { XCTFail("основной ПК — новое подключение") }
        XCTAssertEqual(builtin.connects.map(\.0), ["100.64.0.7", "100.101.102.103"])
        XCTAssertTrue(moonlight.launched.isEmpty, "Moonlight не запускается")

        var notes: [String] = []
        session.notify = { title, _ in notes.append(title) }
        XCTAssertEqual(session.open(work, pc: PCTarget(host: "", name: "Пустой", source: .link)), .noAddress)
        XCTAssertEqual(notes, ["Адрес ПК не задан"])
    }

    func testSameHostIgnoresCase() {
        XCTAssertTrue(DesktopSession.sameHost("Ptah.tail.ts.net", "ptah.tail.ts.net"))
        XCTAssertTrue(DesktopSession.sameHost(nil, nil))
        XCTAssertFalse(DesktopSession.sameHost("100.64.0.7", nil))
        XCTAssertFalse(DesktopSession.sameHost("100.64.0.7", "100.64.0.8"))
    }
}

// MARK: - Правки ревью PR #323 (pc-row-fix1-1221)

extension PCDesktopTests {
    private var ptahPC: PCTarget { PCTarget(host: "100.64.0.7", name: "ptah", source: .link) }

    /// HIGH-1: «Отключиться» блокирует ПК стрима, а не первый ПК MU Link; ПК стрима нет в MU Link — Win+L в стрим.
    @MainActor
    func testDisconnectLocksTheStreamedPC() async {
        let moonlight = FakeMoonlight()
        var clock = Date()
        // Между запусками — больше `startingTimeout`: повтор не считается «Moonlight ещё запускается».
        let (session, monitor, _) = make(moonlight, now: { clock })
        let locker = FakeLocker(), keys = FakeKeys()
        session.locker = locker
        session.keySender = keys
        locker.result = .confirmed
        let work = monitor.presets[0]

        _ = session.open(work, pc: ptahPC)
        moonlight.isRunning = true
        let r1 = await session.disconnect()
        XCTAssertEqual(r1, .confirmed)
        XCTAssertEqual(locker.hosts, ["100.64.0.7"], "блокируется ptah — ПК стрима")
        XCTAssertEqual(keys.sent, 0)

        // Основной ПК — его адрес.
        moonlight.isRunning = false
        clock += DesktopSession.startingTimeout + 1
        XCTAssertNotEqual(session.open(work), .busy)
        moonlight.isRunning = true
        _ = await session.disconnect()
        XCTAssertEqual(locker.hosts.last, "100.101.102.103")

        // ptah не связан по MU Link — не «подтверждено» чужим ПК, а Win+L в стрим.
        locker.unknown = ["100.64.0.7"]
        moonlight.isRunning = false
        clock += DesktopSession.startingTimeout + 1
        XCTAssertNotEqual(session.open(work, pc: ptahPC), .busy)
        moonlight.isRunning = true
        let r3 = await session.disconnect()
        XCTAssertEqual(locker.hosts.last, "100.64.0.7")
        if case .unconfirmed? = r3 {} else { XCTFail("без MU Link — Win+L без подтверждения, а не \(String(describing: r3))") }
        XCTAssertEqual(keys.sent, 1, "запасной путь — Win+L в стрим")
    }

    /// LOW-1: точка плашки и зависший стрим Moonlight другого ПК — по его строке; основной — по монитору, как раньше.
    @MainActor
    func testOtherPCDotAndHungStream() {
        let moonlight = FakeMoonlight()
        var clock = Date()
        let (session, monitor, _) = make(moonlight, now: { clock })
        _ = session.open(monitor.presets[0], pc: ptahPC)
        moonlight.isRunning = true
        XCTAssertNil(session.otherReachable, "пока строка не пришла — неизвестно")
        XCTAssertEqual(StreamBar.dotState(main: false, monitor: .online, other: session.otherReachable), .checking, "неизвестно — серая")

        let started = clock
        session.noteOtherPC(host: "100.64.0.7", reachable: true, offlineSince: nil)
        XCTAssertEqual(StreamBar.dotState(main: false, monitor: .gone, other: session.otherReachable), .online, "ptah на связи — зелёная")
        session.noteOtherPC(host: "100.101.102.103", reachable: false, offlineSince: started.addingTimeInterval(-600))
        XCTAssertEqual(session.otherReachable, true, "строка другого ПК — не про стрим")
        XCTAssertEqual(moonlight.terminated, 0)

        // MU Link ptah замолчал через 10 с после начала стрима.
        let silent = started.addingTimeInterval(10)
        clock = silent.addingTimeInterval(30)
        session.noteOtherPC(host: "100.64.0.7", reachable: false, offlineSince: silent)
        XCTAssertEqual(StreamBar.dotState(main: false, monitor: .online, other: session.otherReachable), .checking, "ptah молчит — серая")
        XCTAssertEqual(moonlight.terminated, 0, "молчит меньше минуты — не закрываем")
        clock = silent.addingTimeInterval(DesktopSession.otherGoneAfter)
        session.noteOtherPC(host: "100.64.0.7", reachable: false, offlineSince: silent)
        XCTAssertEqual(moonlight.terminated, 1, "ptah пропал — зависший стрим закрыт")
        XCTAssertNil(session.activeTarget)

        // Основной ПК: строка не решает, только монитор.
        moonlight.isRunning = false
        clock += DesktopSession.startingTimeout + 1
        if case .launched = session.open(monitor.presets[0]) {} else { XCTFail("основной ПК — запуск") }
        XCTAssertTrue(session.activeIsMain)
        moonlight.isRunning = true
        session.noteOtherPC(host: "100.101.102.103", reachable: false, offlineSince: clock.addingTimeInterval(-600))
        XCTAssertEqual(moonlight.terminated, 1)
        XCTAssertEqual(StreamBar.dotState(main: true, monitor: .sunshineDown, other: false), .sunshineDown)
    }

    /// LOW-4: плашка стрима другого ПК — его имя, без пинга основного.
    @MainActor
    func testStreamBarForOtherPC() {
        let moonlight = FakeMoonlight()
        let (session, monitor, _) = make(moonlight)
        _ = session.open(monitor.presets[0], pc: ptahPC)
        XCTAssertFalse(session.activeIsMain)
        XCTAssertEqual(session.activeTarget?.name, "ptah")
        XCTAssertEqual(StreamBar.text(name: session.activeTarget?.name ?? "", preset: session.activePreset, pingMs: nil), "ptah · пресет 2560×1664")
    }

    /// LOW-4: «Moonlight уже открыт» (не Mac Utils) из строки другого ПК — вопрос называет ПК, «Переподключить» — его адрес.
    @MainActor
    func testReconnectQuestionForOtherPC() async {
        let moonlight = FakeMoonlight()
        moonlight.isRunning = true
        let (session, monitor, _) = make(moonlight)
        var asked: [DesktopSession.ReconnectQuestion] = []
        session.ask = { asked.append($0) }
        XCTAssertEqual(session.open(monitor.presets[0], pc: ptahPC), .asked)
        XCTAssertEqual(asked.count, 1)
        XCTAssertTrue(asked[0].detail.contains("«ptah»"), asked[0].detail)
        asked[0].reconnect()
        await session.relaunchTask?.value
        XCTAssertEqual(moonlight.launched.last?[5], "100.64.0.7")
        XCTAssertEqual(session.activeTarget, ptahPC)

        // Основной ПК — прежний текст, без имени.
        let other = FakeMoonlight()
        other.isRunning = true
        let (main, mainMonitor, _) = make(other)
        main.ask = { asked.append($0) }
        XCTAssertEqual(main.open(mainMonitor.presets[0]), .asked)
        XCTAssertEqual(asked.last?.detail, "Переподключить с пресетом «Работа · 2560×1664 · 60»? Текущий стрим закроется.")
    }

    /// LOW-2: ПК нет среди хостов Moonlight — понятный тост до «not paired» от Moonlight; основной (он в Moonlight) — без тоста.
    @MainActor
    func testNoticeWhenMoonlightDoesNotKnowPC() {
        let moonlight = FakeMoonlight()
        var clock = Date()
        let (session, monitor, _) = make(moonlight, now: { clock })
        var notes: [String] = []
        session.notify = { title, _ in notes.append(title) }
        _ = session.open(monitor.presets[0])
        XCTAssertEqual(notes, [], "основной ПК есть в Moonlight")
        clock += DesktopSession.startingTimeout + 1
        _ = session.open(monitor.presets[0], pc: ptahPC)
        XCTAssertEqual(notes, ["ПК «ptah» не найден в Moonlight"])
        XCTAssertEqual(moonlight.launched.count, 2, "всё равно запускаем: адрес мог быть записан в Moonlight иначе")
        // Ещё раз тот же ПК — без повторного тоста.
        moonlight.isRunning = false
        clock += DesktopSession.startingTimeout + 1
        _ = session.open(monitor.presets[1], pc: ptahPC)
        XCTAssertEqual(moonlight.launched.count, 3)
        XCTAssertEqual(notes, ["ПК «ptah» не найден в Moonlight"], "раз на ПК")
    }
}

// MARK: - pc-row-fix3-1221

extension PCDesktopTests {
    /// «Вне PR» из ревью 3: MU Link ПК молчал ещё до начала стрима (агент упал, RDP закрыт, а Sunshine жив) — стрим идёт
    /// без MU Link, это не зависший: не закрываем, сколько бы ни молчал.
    @MainActor
    func testStreamStartedWithSilentLinkIsNotHung() async {
        let moonlight = FakeMoonlight()
        var clock = Date()
        var lines: [String] = []
        let (session, monitor, _) = make(moonlight, trace: { lines.append($0) }, now: { clock })
        let ptah = PCTarget(host: "100.64.0.7", name: "ptah", source: .link)
        let silentSince = clock.addingTimeInterval(-300)
        _ = session.open(monitor.presets[0], pc: ptah)
        moonlight.isRunning = true
        clock += 600
        session.noteOtherPC(host: "100.64.0.7", reachable: false, offlineSince: silentSince)
        XCTAssertEqual(moonlight.terminated, 0, "MU Link молчал до стрима — стрим живой")
        XCTAssertEqual(session.activeTarget, ptah)
        XCTAssertEqual(session.otherReachable, false, "точка — серая: по строке ПК не на связи")
        // Строки ПК обновляются каждые ≈ 5 с — в журнал это пишется один раз на стрим.
        for _ in 0..<5 {
            clock += 5
            session.noteOtherPC(host: "100.64.0.7", reachable: false, offlineSince: silentSince)
        }
        XCTAssertEqual(lines.filter { $0.contains("с начала стрима") }.count, 1, "раз на стрим")
        // Новый стрим того же ПК (переподключение) — снова можно один раз.
        _ = await session.disconnect()
        moonlight.isRunning = false
        clock += DesktopSession.startingTimeout + 1
        _ = session.open(monitor.presets[0], pc: ptah)
        moonlight.isRunning = true
        clock += 5
        session.noteOtherPC(host: "100.64.0.7", reachable: false, offlineSince: silentSince)
        XCTAssertEqual(lines.filter { $0.contains("с начала стрима") }.count, 2)
    }
}
