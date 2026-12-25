import CoreGraphics
import XCTest
@testable import MUDock

final class WidgetLogicTests: XCTestCase {
    private func window(_ id: CGWindowID, pid: pid_t = 10, app: String = "com.example.build", title: String = "Build") -> DockWidgetWindow {
        DockWidgetWindow(id: id, pid: pid, bundleID: app, appName: "Build", title: title, frame: CGRect(x: 0, y: 0, width: 1000, height: 500), isOnScreen: true)
    }
    private var config: MiniWindowConfig { MiniWindowConfig(bundleID: "com.example.build", appName: "Build", title: "Build", windowID: 1, pid: 10) }

    // MARK: Настройки

    func testNothingByDefaultAndRoundTrip() throws {
        let name = "MUDockTests.widgets.\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = DockWidgetStore(defaults)
        XCTAssertTrue(store.load().windows.isEmpty)
        XCTAssertTrue(store.load().monitor.readings.isEmpty)
        XCTAssertFalse(store.load().music)
        var settings = DockWidgetSettings()
        settings.windows = [config]
        settings.windows[0].crop = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        settings.monitor.readings = [.memory, .cpu]
        settings.music = true
        store.save(settings)
        XCTAssertEqual(store.load(), settings)
    }

    func testBrokenPartsDoNotLoseTheRest() throws {
        var settings = DockWidgetSettings()
        settings.windows = [config]
        let tile = String(decoding: try JSONEncoder().encode(config), as: UTF8.self)
        let json = "{\"windows\":[{\"bad\":1},\(tile)],\"monitor\":{\"readings\":[\"cpu\",\"future\",\"cpu\",\"disk\"],\"alert\":55,\"period\":5}}"
        let loaded = try JSONDecoder().decode(DockWidgetSettings.self, from: Data(json.utf8))
        XCTAssertEqual(loaded.windows.map(\.title), ["Build"])
        XCTAssertEqual(loaded.monitor.readings, [.cpu, .disk])
        XCTAssertEqual(loaded.monitor.alert, 80)
        XCTAssertEqual(loaded.monitor.period, 5)
    }

    /// Запись другой версии: полей не хватает, значения незнакомы — плитка остаётся.
    func testTileFromOtherVersionSurvives() throws {
        func load(_ json: String) throws -> MiniWindowConfig { try JSONDecoder().decode(MiniWindowConfig.self, from: Data(json.utf8)) }
        let bare = try load(#"{"bundleID":"a.b"}"#)
        XCTAssertEqual(bare.appName, "a.b")
        XCTAssertEqual(bare.crop, MiniWindowConfig.whole)
        XCTAssertEqual([bare.size == .medium, bare.click == .open, bare.signal == .none, bare.isSmooth, bare.display == nil], [true, true, true, false, true])
        let future = try load(#"{"bundleID":"a.b","title":"T","windowID":7,"pid":3,"size":"huge","click":"dance","signal":5,"crop":[[2,2],[1,1]],"new":true}"#)
        XCTAssertEqual([future.title, future.size.rawValue, future.click.rawValue, future.signal.rawValue], ["T", "medium", "open", "none"])
        XCTAssertEqual(future.windowID, 7)
        XCTAssertEqual(future.crop, MiniWindowConfig.whole)
        XCTAssertThrowsError(try load(#"{"title":"T"}"#))
    }

    func testMonitorKeepsOrderAndStopsAtSix() {
        var monitor = MonitorConfig()
        for reading in [MonitorReading.disk, .cpu, .memory, .gpu, .uptime, .battery, .upload] { monitor.toggle(reading) }
        XCTAssertEqual(monitor.readings, [.disk, .cpu, .memory, .gpu, .uptime, .battery])
        monitor.toggle(.disk)
        monitor.toggle(.upload)
        XCTAssertEqual(monitor.readings, [.cpu, .memory, .gpu, .uptime, .battery, .upload])
    }

    func testAlertOnlyForLoad() {
        var monitor = MonitorConfig()
        XCTAssertTrue(monitor.isHigh(.cpu, 0.8))
        XCTAssertFalse(monitor.isHigh(.cpu, 0.79))
        XCTAssertFalse(monitor.isHigh(.battery, 1))
        XCTAssertFalse(monitor.isHigh(.cpu, nil))
        monitor.alert = 0
        XCTAssertFalse(monitor.isHigh(.cpu, 1))
    }

    // MARK: Какое окно (W5)

    func testFindsSameWindowEvenWithNewTitle() {
        XCTAssertEqual(MiniWindowMatch.find(config, in: [window(1, title: "Other"), window(2)]), .found(window(1, title: "Other")))
    }

    /// Соседнее окно было открыто и раньше: на место закрытого его не ставим, хоть заголовок и тот же.
    func testClosedWindowIsNotReplacedByOldNeighbour() {
        XCTAssertEqual(MiniWindowMatch.find(config, in: [window(2)], siblings: [2]), .missing)
        XCTAssertEqual(MiniWindowMatch.find(config, in: [window(2)], taken: [2]), .missing, "его показывает другая плитка")
    }

    func testReopenedWindowIsPickedUp() {
        // Единственное окно программы — без вопросов, даже с другим заголовком.
        XCTAssertEqual(MiniWindowMatch.find(config, in: [window(5, title: "Call")]), .found(window(5, title: "Call")))
        // Рядом старое окно: новое должно быть похожим — теми же словами или размером.
        XCTAssertEqual(MiniWindowMatch.find(config, in: [window(2, title: "Main"), window(5, title: "Call")], siblings: [2]), .missing)
        let size = window(5).frame.size
        XCTAssertEqual(MiniWindowMatch.find(config, in: [window(2, title: "Main"), window(5, title: "Call")], siblings: [2], size: size), .found(window(5, title: "Call")))
        XCTAssertEqual(MiniWindowMatch.find(config, in: [window(5, title: "Call"), window(6, title: "Log")], size: size), .ambiguous)
        var call = config
        call.title = "Call 0:12, +380 44 000 00 00"
        XCTAssertEqual(MiniWindowMatch.find(call, in: [window(2, title: "Main"), window(5, title: "Call 0:01, +380 44 111 11 11")], siblings: [2]),
                       .found(window(5, title: "Call 0:01, +380 44 111 11 11")))
    }

    func testAfterRestartFindsByTitleOrAsks() {
        XCTAssertEqual(MiniWindowMatch.find(config, in: [window(7, pid: 20), window(8, pid: 20, title: "Log")]), .found(window(7, pid: 20)))
        XCTAssertEqual(MiniWindowMatch.find(config, in: [window(7, pid: 20), window(8, pid: 20)]), .ambiguous)
        XCTAssertEqual(MiniWindowMatch.find(config, in: [window(7, pid: 20, app: "com.example.other")]), .missing)
        var untitled = config
        untitled.title = ""
        XCTAssertEqual(MiniWindowMatch.find(untitled, in: [window(7, pid: 20, title: ""), window(8, pid: 20, title: "")]), .missing)
    }

    // MARK: Вытащенное окно

    func testPopoutGrip() {
        let frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        for (point, x, y) in [(CGPoint(x: 150, y: 100), 0, 0), (CGPoint(x: 290, y: 10), 1, -1), (CGPoint(x: 5, y: 190), -1, 1), (CGPoint(x: 298, y: 100), 1, 0),
                              (CGPoint(x: 150, y: 2), 0, -1), (CGPoint(x: 290, y: 100), 0, 0)] {
            XCTAssertEqual(PopoutPlace.grip(at: point, in: frame), PopoutPlace.Grip(x: CGFloat(x), y: CGFloat(y)), "\(point)")
        }
    }

    /// Любой угол и край, любой размах: окно на экране, пропорции прежние, закреплённая сторона стоит.
    func testPopoutResizeStaysOnScreen() {
        let area = CGRect(x: 0, y: 50, width: 1000, height: 700), bar: CGFloat = 40
        for start in [CGRect(x: 300, y: 300, width: 320, height: 240), CGRect(x: 0, y: 50, width: 360, height: 76), CGRect(x: 700, y: 400, width: 240, height: 300)] {
            for x in [-1, 0, 1] { for y in [-1, 0, 1] where x != 0 || y != 0 { for move in [-2000, -30, 0, 30, 2000] {
                let grip = PopoutPlace.Grip(x: CGFloat(x), y: CGFloat(y)), note = "\(start) \(x) \(y) \(move)"
                let next = PopoutPlace.resized(start, grip, by: CGSize(width: move, height: move), in: area, bar: bar)
                XCTAssertTrue(area.contains(next), note)
                XCTAssertEqual(x < 0 ? next.maxX : next.minX, x < 0 ? start.maxX : start.minX, note)
                XCTAssertEqual(y > 0 ? next.minY : next.maxY, y > 0 ? start.minY : start.maxY, note)
                XCTAssertEqual(next.height - bar, next.width / (start.width / (start.height - bar)), accuracy: 1.01, note)
                XCTAssertGreaterThanOrEqual(next.width, min(start.width, PopoutPlace.minWidth), note)
            } } }
        }
    }

    func testPopoutPlacesSurviveDamage() throws {
        var settings = DockWidgetSettings()
        settings.popouts = ["t": ["good": CGRect(x: 1, y: 2, width: 300, height: 200), "bad": CGRect(x: 0, y: 0, width: 0, height: 0)]]
        XCTAssertEqual(try JSONDecoder().decode(DockWidgetSettings.self, from: JSONEncoder().encode(settings)).popouts, ["t": ["good": CGRect(x: 1, y: 2, width: 300, height: 200)]])
        XCTAssertEqual(try JSONDecoder().decode(DockWidgetSettings.self, from: Data(#"{"music":true,"popouts":7}"#.utf8)).popouts, [:])
    }

    // MARK: Захват

    func testPlanTakesOnlyThePartAtTileSize() {
        let plan = MiniWindowPlan(window: CGSize(width: 1000, height: 500), crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 1), target: CGSize(width: 100, height: 50), scale: 2, isSmooth: false)
        XCTAssertEqual(plan.source, CGRect(x: 500, y: 0, width: 500, height: 500))
        XCTAssertEqual([plan.width, plan.height, plan.fps], [100, 100, 1])
        let small = MiniWindowPlan(window: CGSize(width: 40, height: 20), crop: MiniWindowConfig.whole, target: CGSize(width: 400, height: 400), scale: 2, isSmooth: true)
        XCTAssertEqual([small.width, small.height, small.fps], [80, 40, 15])
    }

    /// Дробное начало области — пустая полоса на картинке: берём целые точки и не выходим за окно.
    func testPlanUsesWholePoints() {
        let window = CGSize(width: 1324, height: 1073)
        for crop in [CGRect(x: 0.0213, y: 0.0407, width: 0.2031, height: 0.1303), CGRect(x: 0.9333, y: 0.95, width: 0.0667, height: 0.05)] {
            let source = MiniWindowPlan(window: window, crop: crop, target: CGSize(width: 900, height: 500), scale: 2, isSmooth: true).source
            XCTAssertEqual(source, source.integral)
            XCTAssertTrue(CGRect(origin: .zero, size: window).contains(source))
            XCTAssertEqual(source.width, crop.width * window.width, accuracy: 1)
        }
    }

    func testPrintSeesChangeButNotNoise() {
        let side = 48
        func image(_ value: (Int, Int) -> UInt8) -> [UInt8] {
            var bytes = [UInt8](repeating: 255, count: side * side * 4)
            for y in 0..<side { for x in 0..<side { for c in 0..<3 { bytes[(y * side + x) * 4 + c] = value(x, y) } } }
            return bytes.withUnsafeBytes { MiniWindowPrint.of($0.baseAddress!, width: side, height: side, bytesPerRow: side * 4) }
        }
        let gray = image { _, _ in 100 }
        XCTAssertEqual(gray.count, MiniWindowPrint.columns * MiniWindowPrint.rows)
        XCTAssertFalse(MiniWindowPrint.isChanged(gray, image { _, _ in 101 }))
        XCTAssertTrue(MiniWindowPrint.isChanged(gray, image { x, y in x < 6 && y < 6 ? 200 : 100 }))
        XCTAssertFalse(MiniWindowPrint.isChanged([], gray))
    }

    // MARK: Сигнал (W7)

    func testFrozenAfterTenSecondsOfSilence() {
        var signal = MiniWindowSignal(.frozen)
        for now in 1...4 { signal.change(now: TimeInterval(now)) }
        signal.tick(now: 13.9, isVisible: true, isWatched: false)
        XCTAssertFalse(signal.isOn)
        signal.tick(now: 14, isVisible: true, isWatched: false)
        XCTAssertTrue(signal.isOn)
    }

    func testFrozenIgnoresHiddenWindowsAndSingleChange() {
        var hidden = MiniWindowSignal(.frozen)
        for now in 1...4 { hidden.change(now: TimeInterval(now)) }
        hidden.tick(now: 5, isVisible: false, isWatched: false)
        hidden.tick(now: 40, isVisible: true, isWatched: false)
        XCTAssertFalse(hidden.isOn)
        var once = MiniWindowSignal(.frozen)
        once.change(now: 1)
        once.tick(now: 30, isVisible: true, isWatched: false)
        XCTAssertFalse(once.isOn)
    }

    func testCoveredWindow() {
        let small = CGRect(x: 10, y: 10, width: 50, height: 50), large = CGRect(x: 0, y: 0, width: 100, height: 100)
        XCTAssertTrue(MiniWindowCover.isCovered(1, in: [(2, large), (1, small)]))
        XCTAssertFalse(MiniWindowCover.isCovered(1, in: [(1, small), (2, large)]))
        XCTAssertFalse(MiniWindowCover.isCovered(1, in: [(2, small), (1, large)]))
        XCTAssertTrue(MiniWindowCover.isCovered(1, in: []))
    }

    // MARK: Рамка

    func testCropStaysInsideAndNotEmpty() {
        let crop = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        XCTAssertEqual(MiniWindowCrop.drag(crop, .bottomRight, to: CGPoint(x: 5, y: 5)), CGRect(x: 0.2, y: 0.2, width: 0.8, height: 0.8))
        let tiny = MiniWindowCrop.drag(crop, .topLeft, to: CGPoint(x: 0.9, y: 0.9))
        XCTAssertEqual(tiny.width, MiniWindowCrop.minSide, accuracy: 0.0001)
        XCTAssertEqual(tiny.maxX, 0.7, accuracy: 0.0001)
        XCTAssertEqual(MiniWindowCrop.move(crop, by: CGSize(width: 9, height: -9)), CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
    }

    // MARK: Полоса

    func testLayoutLengthMatchesPlaces() throws {
        XCTAssertEqual(WidgetLayout(tiles: [], readings: [], iconSize: 48, isVertical: false, hasTrash: true).length, 0)
        for isVertical in [false, true] {
            let layout = WidgetLayout(tiles: [config, config], readings: [.cpu, .memory], iconSize: 48, isVertical: isVertical, hasTrash: true)
            let last = try XCTUnwrap(layout.places.last)
            XCTAssertEqual(last.element, .monitor)
            XCTAssertEqual(layout.length, last.start + last.length + WidgetLayout.spacing + WidgetLayout.divider)
        }
    }

    /// Сеть — двумя строками в одном месте, остальное в порядке включения; сбоку ширина не нужна, высота своя.
    func testMonitorCells() {
        XCTAssertEqual(WidgetLayout.cells([.cpu, .upload, .memory, .download, .disk]), [.ring(.cpu), .net([.download, .upload]), .ring(.memory), .text(.disk)])
        XCTAssertEqual(WidgetLayout.cells([.upload]), [.net([.upload])])
        XCTAssertEqual(WidgetLayout.monitor([.cpu, .memory], iconSize: 48, isVertical: false), 102)
        XCTAssertEqual(WidgetLayout.monitor([.cpu, .memory], iconSize: 48, isVertical: true), 102)
        XCTAssertEqual(WidgetLayout.monitor([.cpu], iconSize: 64, isVertical: false), 64)
    }

    /// Дуга — только у доли от целого: пинг и температура показывают число без неё.
    func testRingLabelsAndScale() {
        func label(_ value: MonitorValue?, _ reading: MonitorReading) -> String { let l = MonitorRing.label(value, reading); return l.number + l.sign }
        XCTAssertEqual(label(MonitorValue("5 %", fraction: 0.05), .cpu), "5%")
        XCTAssertEqual(label(MonitorValue("78 % ⚡", fraction: 0.78, isCharging: true), .battery), "78⚡")
        XCTAssertEqual(label(MonitorValue("18 мс", number: 18), .internetPing), "18")
        XCTAssertEqual(label(MonitorValue("62°", number: 62), .temperature), "62°")
        XCTAssertEqual(label(MonitorValue("нет связи"), .pcPing), "—")
        XCTAssertEqual(label(MonitorValue("…"), .pcPing), "…")
        XCTAssertEqual(label(nil, .cpu), "—")
        XCTAssertEqual(MonitorReading.allCases.filter(\.hasScale), [.cpu, .memory, .gpu, .battery])
    }

    func testMusicTime() {
        let start = Date(timeIntervalSince1970: 1000), later = start.addingTimeInterval(30)
        var state = MusicState(kind: .playing, duration: 100, elapsed: 20, receivedAt: start)
        XCTAssertEqual(state.position(at: later), 50)
        XCTAssertEqual(state.share(at: start.addingTimeInterval(900)), 1)
        // Очередное сообщение о том же треке — не новость, перемотка и пауза — новость.
        var next = MusicState(kind: .playing, duration: 100, elapsed: 50.4, receivedAt: later)
        XCTAssertTrue(next.continues(state, at: later))
        next.elapsed = 80
        XCTAssertFalse(next.continues(state, at: later))
        (next.elapsed, next.kind) = (50, .paused)
        XCTAssertFalse(next.continues(state, at: later))
        state.kind = .paused
        XCTAssertEqual(state.position(at: later), 20)
        state.duration = 0
        XCTAssertFalse(state.hasTime)
        XCTAssertEqual(state.share(at: later), 0)
        XCTAssertEqual(MusicState.time(84), "1:24")
        XCTAssertEqual(MusicState.time(3725), "1:02:05")
        XCTAssertEqual(MusicState.time(.nan), "0:00")
    }

    func testPlaceUnderCursor() throws {
        let layout = WidgetLayout(tiles: [config], readings: [.cpu], iconSize: 48, isVertical: false, hasTrash: false)
        func strip(_ placement: DockPlacement, _ frame: CGRect) -> DockWidgetStrip {
            DockWidgetStrip(display: 1, frame: frame, panel: frame, visible: CGRect(x: 0, y: 0, width: 1000, height: 800), placement: placement, isShown: true)
        }
        let bottom = strip(.bottom, CGRect(x: 100, y: 0, width: layout.length, height: 60))
        XCTAssertEqual(layout.place(at: CGPoint(x: 100 + layout.places[0].start + 1, y: 30), in: bottom)?.element, layout.places[0].element)
        XCTAssertEqual(layout.place(at: CGPoint(x: 100 + layout.length - 1, y: 30), in: bottom)?.element, .monitor)
        XCTAssertNil(layout.place(at: CGPoint(x: 100, y: 30), in: bottom))
        XCTAssertEqual(WidgetLayout.anchor(layout.places[0], in: bottom).y, 60)
        // Сбоку первый виджет — сверху.
        let left = strip(.left, CGRect(x: 0, y: 100, width: 60, height: layout.length))
        XCTAssertEqual(layout.place(at: CGPoint(x: 30, y: 100 + layout.length - layout.places[0].start - 1), in: left)?.element, layout.places[0].element)
    }

    /// Большая картинка: крупная область один к одному, маленькая — на пол-экрана, на экран помещается всегда; пропорции прежние.
    func testPopoutStartsReadable() {
        let screen = CGSize(width: 1710, height: 1000)
        XCTAssertEqual(PopoutPlace.picture(CGSize(width: 1000, height: 600), in: screen, bar: 40), CGSize(width: 1000, height: 600))
        XCTAssertEqual(PopoutPlace.picture(CGSize(width: 180, height: 60), in: screen, bar: 40), CGSize(width: 855, height: 285))
        // Высокая узкая — по высоте.
        XCTAssertEqual(PopoutPlace.picture(CGSize(width: 100, height: 125), in: screen, bar: 40), CGSize(width: 400, height: 500))
        let huge = PopoutPlace.picture(CGSize(width: 3000, height: 1500), in: screen, bar: 40)
        XCTAssertLessThanOrEqual(huge.height, 760)
        XCTAssertEqual(huge.width / huge.height, 2, accuracy: 0.01)
    }

    /// Плитка по пропорциям картинки: полей нет, пока хватает места.
    func testTileFollowsPicture() {
        var tile = MiniWindowConfig(bundleID: "a", appName: "A", title: "", windowID: 1, pid: 1)
        func length(_ size: MiniWindowConfig.Size, _ aspect: CGFloat?, isVertical: Bool = false) -> CGFloat {
            (tile.size, tile.aspect) = (size, aspect)
            return MiniWindowMetrics.length(tile, iconSize: 50, isVertical: isVertical)
        }
        XCTAssertEqual(length(.large, nil), 150, "окна ещё не видели")
        XCTAssertEqual(length(.large, 2.4), 120)
        XCTAssertEqual(length(.medium, 2.4), 100)
        XCTAssertEqual(length(.large, 4), 200)
        XCTAssertEqual(length(.large, 9), 225)
        XCTAssertEqual(length(.medium, 0.2), 30)
        XCTAssertEqual(length(.large, 2, isVertical: true), 30)
        XCTAssertEqual(length(.large, 0.8, isVertical: true), 63)
    }

    func testPopoutKeepsProportions() {
        let area = CGRect(x: 0, y: 0, width: 1710, height: 1000), frame = CGRect(x: 100, y: 300, width: 400, height: 240)
        XCTAssertEqual(PopoutPlace.fitted(frame, aspect: 2, in: area, bar: 40), frame)
        XCTAssertEqual(PopoutPlace.fitted(frame, aspect: 4, in: area, bar: 40), CGRect(x: 100, y: 400, width: 400, height: 140))
        let tall = PopoutPlace.fitted(frame, aspect: 0.25, in: area, bar: 40)
        XCTAssertTrue(area.contains(tall))
        XCTAssertEqual(tall.width / (tall.height - 40), 0.25, accuracy: 0.01)
    }
}
