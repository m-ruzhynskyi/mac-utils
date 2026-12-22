import CoreGraphics
import XCTest
@testable import MUStreamCore

final class SessionMachineTests: XCTestCase {
    private func run(_ events: [SessionEvent]) -> SessionMachine {
        var machine = SessionMachine()
        events.forEach { machine.apply($0) }
        return machine
    }

    func testFirstConnectionWithPairing() {
        var machine = SessionMachine()
        var seen: [String] = []
        for event in [SessionEvent.start, .needsPairing(pin: "0417"), .paired, .launching, .stage("RTSP"), .stage("відео"), .connected, .firstFrame] where machine.apply(event) {
            seen.append(machine.state.name)
        }
        XCTAssertEqual(seen, ["checking", "pairing", "checking", "launching", "connecting", "connecting", "waiting-for-video", "streaming"])
        XCTAssertTrue(machine.state.isActive)
    }

    func testFirstReasonWins() {
        var machine = run([.start, .launching, .stage("RTSP"), .finish(.failed(.noVideo))])
        XCTAssertFalse(machine.apply(.finish(.user)))
        XCTAssertFalse(machine.apply(.connected))
        XCTAssertFalse(machine.apply(.firstFrame))
        XCTAssertEqual(machine.state, .ended(.failed(.noVideo)))
        XCTAssertTrue(machine.apply(.start), "після завершення можна почати знову")
        XCTAssertEqual(machine.state, .checking)
    }

    func testFrameBeforeConnectedKeepsStreaming() {
        var machine = run([.start, .launching, .stage("відео"), .firstFrame])
        XCTAssertEqual(machine.state, .streaming)
        XCTAssertFalse(machine.apply(.connected))
        XCTAssertFalse(machine.apply(.stage("звук")))
        XCTAssertEqual(machine.state, .streaming)
    }

    func testOutOfOrderEventsAreIgnored() {
        XCTAssertEqual(run([.connected, .firstFrame, .finish(.user)]).state, .idle)
        XCTAssertEqual(run([.start, .firstFrame]).state, .checking)
        XCTAssertEqual(run([.start, .start]).state, .checking)
    }

    func testTerminationCodes() {
        XCTAssertEqual(StreamFailure.termination(0), .host)
        XCTAssertEqual(StreamFailure.termination(-100), .failed(.noVideo))
        XCTAssertEqual(StreamFailure.termination(-101), .failed(.noVideo))
        XCTAssertEqual(StreamFailure.termination(60), .failed(.connectionLost(60)))
    }
}

final class ControlProtocolTests: XCTestCase {
    private func command(_ text: String) -> ControlCommand? { ControlCommand(line: Data(text.utf8)) }
    private func json(_ event: ControlEvent, session: Int? = nil) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: event.line(session: session))) as? [String: Any] ?? [:]
    }

    func testCommands() {
        XCTAssertEqual(command(#"{"cmd":"disconnect"}"#), .disconnect)
        XCTAssertEqual(command(#"{"cmd":"quit","future":1}"#), .quit, "нові поля не заважають")
        var settings = StreamSettings()
        settings.width = 2560
        settings.height = 1664
        XCTAssertEqual(command(#"{"cmd":"connect","host":"pc","settings":{"width":2560,"height":1664}}"#), .connect(host: "pc", settings: settings))
        XCTAssertEqual(command(#"{"cmd":"connect","host":"pc"}"#), .connect(host: "pc", settings: StreamSettings()))
        for bad in [#"{"cmd":"connect"}"#, #"{"cmd":"format-disk"}"#, "{", "", "[]"] { XCTAssertNil(command(bad), bad) }
    }

    func testSettingsAreClamped() {
        guard case let .connect(_, s, _)? = command(#"{"cmd":"connect","host":"pc","settings":{"width":99999,"height":1081,"fps":0,"bitrateKbps":-5}}"#) else { return XCTFail() }
        XCTAssertEqual([s.width, s.height, s.fps, s.bitrateKbps], [7680, 1080, 10, 500])
    }

    /// Як у Moonlight (`getDefaultBitrate`): 2560×1664@60 — 45, з 4:4:4 — 90 Мбіт/с; не більше 150.
    func testAutoBitrateLikeMoonlight() {
        func auto(_ w: Int, _ h: Int, _ fps: Int, _ yuv: Bool = false) -> Int { StreamSettings.autoBitrate(width: w, height: h, fps: fps, yuv444: yuv) / 1000 }
        XCTAssertEqual(auto(2560, 1664, 60), 45)
        XCTAssertEqual(auto(2560, 1664, 60, true), 90)
        XCTAssertEqual(auto(3420, 2224, 60), 74)
        XCTAssertEqual(auto(1920, 1080, 60), 20)
        XCTAssertEqual(auto(1920, 1080, 30), 10)
        XCTAssertEqual(auto(1280, 720, 60), 10)
        XCTAssertEqual(auto(2560, 1440, 120), 57, "вище 60 к/с — повільніше за лінійне: 20 × √2 × 2")
        XCTAssertEqual(auto(320, 240, 30), 1, "нижче за найменший рядок таблиці — як він")
        XCTAssertEqual(auto(7680, 4320, 60), 80, "вище 4K — як 4K")
        XCTAssertEqual(auto(3840, 2160, 120, true), 150, "межа кодера")
    }

    /// Свій вибір не перезаписується; без вибору — «авто», а ПК без 4:4:4 — «авто» без нього (як Moonlight).
    func testChosenBitrateIsKept() throws {
        func decoded(_ json: String) throws -> StreamSettings { try JSONDecoder().decode(StreamSettings.self, from: Data(json.utf8)) }
        let chosen = try decoded(#"{"width":2560,"height":1664,"fps":60,"bitrateKbps":20000,"yuv444":true}"#)
        XCTAssertTrue(chosen.customBitrate, "збережене до «авто» і не колишнє типове — вибрали самі")
        XCTAssertEqual(chosen.bitrate(), 20000)
        var old = try decoded(#"{"width":2560,"height":1664,"fps":60,"bitrateKbps":25000,"yuv444":true}"#)
        XCTAssertFalse(old.customBitrate, "колишнє типове — не вибір")
        XCTAssertEqual(old.bitrate(), 90000)
        XCTAssertEqual(old.bitrate(host444: false), 45000)
        old.customBitrate = true
        XCTAssertEqual(old.bitrate(host444: false), 25000)
        let again = try decoded(String(decoding: try JSONEncoder().encode(chosen), as: UTF8.self))
        XCTAssertEqual(again, chosen, "вибір зберігається")
        XCTAssertFalse(StreamSettings().customBitrate)
    }

    /// Екран у «Більше місця» (3420×2224 px), потік 2560×1664 — рідний HiDPI 1280×832; інакше — нічого.
    func testDisplayModeForTheStream() {
        typealias M = DisplayModes.Mode
        let scaled = M(id: 1, width: 1710, height: 1112, pixelWidth: 3420, pixelHeight: 2224, refresh: 60)
        let native = M(id: 2, width: 1280, height: 832, pixelWidth: 2560, pixelHeight: 1664, refresh: 60)
        let lowDPI = M(id: 3, width: 2560, height: 1664, pixelWidth: 2560, pixelHeight: 1664, refresh: 60)
        let native120 = M(id: 4, width: 1280, height: 832, pixelWidth: 2560, pixelHeight: 1664, refresh: 120)
        let odd = M(id: 5, width: 1500, height: 1000, pixelWidth: 2560, pixelHeight: 1664, refresh: 60)
        let modes = [scaled, lowDPI, native, native120, odd]
        XCTAssertEqual(DisplayModes.pick(current: scaled, modes: modes, stream: (2560, 1664)), native, "HiDPI і та сама частота")
        XCTAssertEqual(DisplayModes.pick(current: scaled, modes: [scaled, lowDPI, native120], stream: (2560, 1664)), native120)
        XCTAssertEqual(DisplayModes.pick(current: scaled, modes: [scaled, lowDPI], stream: (2560, 1664)), lowDPI)
        XCTAssertNil(DisplayModes.pick(current: scaled, modes: [scaled, odd], stream: (2560, 1664)), "не цілий масштаб — не 1:1")
        XCTAssertNil(DisplayModes.pick(current: scaled, modes: modes, stream: (3420, 2224)), "уже 1:1")
        XCTAssertNil(DisplayModes.pick(current: native, modes: modes, stream: (2560, 1664)))
        XCTAssertNil(DisplayModes.pick(current: scaled, modes: modes, stream: (1920, 1080)), "такого режиму немає — вибір людини")
        // 4K-монітор і потік 1920×1080: режими з таким буфером є, але панель однаково масштабує — не перемикаємо.
        let k4 = M(id: 10, width: 3840, height: 2160, pixelWidth: 3840, pixelHeight: 2160, refresh: 60)
        let k4Looks = M(id: 11, width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refresh: 60)
        let hd = M(id: 12, width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080, refresh: 60)
        let hdHiDPI = M(id: 13, width: 960, height: 540, pixelWidth: 1920, pixelHeight: 1080, refresh: 60)
        XCTAssertNil(DisplayModes.pick(current: k4Looks, modes: [k4, k4Looks, hd, hdHiDPI], stream: (1920, 1080)), "лише рідна панель")
        XCTAssertEqual(DisplayModes.pick(current: k4, modes: [k4, k4Looks, hd, hdHiDPI], stream: (3840, 2160)), nil, "уже 1:1")
    }

    /// Краї картинки — на межах пікселів: без пів пікселя, що розмазує рядки.
    func testVideoRectIsPixelAligned() {
        let native = PointerMapper(view: CGSize(width: 1280, height: 832), stream: CGSize(width: 2560, height: 1664), pixelsPerPoint: 2)
        XCTAssertEqual(native.video, CGRect(x: 0, y: 0, width: 1280, height: 832), "1:1")
        let scaled = PointerMapper(view: CGSize(width: 1710, height: 1112), stream: CGSize(width: 2560, height: 1664), pixelsPerPoint: 2)
        for edge in [scaled.video.minX, scaled.video.minY, scaled.video.maxX, scaled.video.maxY] {
            XCTAssertEqual((edge * 2).rounded(), edge * 2, "\(scaled.video)")
        }
        XCTAssertEqual(PointerMapper(view: CGSize(width: 1710, height: 1112), stream: CGSize(width: 2560, height: 1664)).video.minY, 0.25, "без масштабу — як було")
        let window = PointerMapper(view: CGSize(width: 1405, height: 913.3), stream: CGSize(width: 2560, height: 1664), pixelsPerPoint: 2)
        XCTAssertLessThanOrEqual(window.video.maxY, 913.3)
        XCTAssertEqual(window.video.width / window.video.height, 2560.0 / 1664, accuracy: 0.002)
    }

    /// Етап 0: рядок від win-window-area → область потоку. Екран ПК іншого розміру, ніж потік, — перерахунок.
    func testCropParsing() {
        let stream = CGSize(width: 2560, height: 1664)
        func parse(_ text: String, _ s: CGSize = stream) -> CGRect? { try? StreamCrop.parse(text, stream: s).get() }
        XCTAssertEqual(parse("MU-AREA x=640 y=120 w=1280 h=900 screen=2560x1664 monitor=1"), CGRect(x: 640, y: 120, width: 1280, height: 900))
        XCTAssertEqual(parse("  MU-AREA w=1280 h=900 x=640 y=120\n"), CGRect(x: 640, y: 120, width: 1280, height: 900), "порядок і пробіли не важать")
        XCTAssertEqual(parse(#"{"area":{"x":10,"y":20,"width":300,"height":200},"screen":{"width":2560,"height":1664},"monitor":1,"process":"b.exe","title":"x=1"}"#),
                       CGRect(x: 10, y: 20, width: 300, height: 200), "JSON утиліти")
        XCTAssertEqual(parse("640,120,1280,900"), CGRect(x: 640, y: 120, width: 1280, height: 900))
        XCTAssertEqual(parse("640 120 1280 900 2560×1664"), CGRect(x: 640, y: 120, width: 1280, height: 900))
        // Екран ПК 3840×2160 (150 %: фізичні пікселі), потік 2560×1440 — область ×2/3.
        XCTAssertEqual(parse("MU-AREA x=300 y=150 w=1500 h=900 screen=3840x2160", CGSize(width: 2560, height: 1440)), CGRect(x: 200, y: 100, width: 1000, height: 600))
        // Інші пропорції, ніж у потоку: Sunshine додає смуги (тут 1920×1080 у 2560×1664 — ×4/3, по 112 px згори й знизу).
        XCTAssertEqual(parse("x=0 y=0 w=1920 h=1080 screen=1920x1080"), CGRect(x: 0, y: 112, width: 2560, height: 1440), "екран без смуг")
        XCTAssertEqual(parse("x=300 y=150 w=960 h=600 screen=1920x1080"), CGRect(x: 400, y: 312, width: 1280, height: 800))
        XCTAssertEqual(parse("x=0 y=0 w=1200 h=1664 screen=1664x1664"), CGRect(x: 448, y: 0, width: 1200, height: 1664), "смуги з боків")
        XCTAssertEqual(parse("x=1500 y=900 w=900 h=900 screen=1920x1080"), CGRect(x: 2000, y: 1312, width: 560, height: 240), "за краєм екрана — не смуга")
        // 125 %: дробові межі — назовні, щоб край вікна не зрізався.
        XCTAssertEqual(parse("x=301 y=151 w=1001 h=601 screen=3200x2000", CGSize(width: 2560, height: 1600)), CGRect(x: 240, y: 120, width: 802, height: 482))
        XCTAssertEqual(parse("MU-AREA x=2400 y=1600 w=500 h=500 screen=2560x1664"), CGRect(x: 2400, y: 1600, width: 160, height: 64), "за краєм — обрізано екраном")
        XCTAssertEqual(StreamCrop.parse("hello", stream: stream), .failure(.noArea))
        XCTAssertEqual(StreamCrop.parse("x=5000 y=0 w=10 h=10", stream: stream), .failure(.empty))
        XCTAssertEqual(StreamCrop.parse("x=0 y=0 w=8 h=8", stream: stream), .failure(.empty), "менше 16 px — помилкова вставка")
        XCTAssertEqual(StreamCrop.parse("1,2,300,400 0x0", stream: stream), .success(CGRect(x: 1, y: 2, width: 300, height: 400)), "0x0 — не розмір: екран = потік")
        XCTAssertEqual(StreamCrop.text(CGRect(x: 640, y: 120, width: 1280, height: 900), stream: stream), "MU-AREA x=640 y=120 w=1280 h=900 screen=2560x1664")
        XCTAssertEqual(parse(StreamCrop.text(CGRect(x: 1, y: 2, width: 300, height: 400), stream: stream)), CGRect(x: 1, y: 2, width: 300, height: 400))
    }

    /// Звичайний розмір на Mac: піксель ПК за 100 % — точка; масштаб Windows і масштаб потоку враховано.
    func testNaturalSize() {
        let stream = CGSize(width: 2560, height: 1664)
        func points(_ text: String, _ stream: CGSize) throws -> CGSize { StreamCrop.naturalSize(text, area: try StreamCrop.parse(text, stream: stream).get(), stream: stream) }
        for (percent, width, height) in [(100, 1200.0, 900.0), (125, 960, 720), (150, 800, 600), (200, 600, 450)] {
            let size = try? points("MU-AREA x=0 y=0 w=1200 h=900 screen=2560x1664 monitor=1 scale=\(percent)", stream)
            XCTAssertEqual(size, CGSize(width: width, height: height), "\(percent) %")
        }
        XCTAssertEqual(try points("MU-AREA x=0 y=0 w=1200 h=900 screen=2560x1664", stream), CGSize(width: 1200, height: 900), "старий рядок без масштабу")
        XCTAssertEqual(try points(#"{"area":{"x":0,"y":0,"width":1200,"height":900},"screen":{"width":2560,"height":1664},"scale":200}"#, stream), CGSize(width: 600, height: 450))
        XCTAssertEqual(try points("0,0,1200,900", stream), CGSize(width: 1200, height: 900))
        XCTAssertEqual(try points("x=0 y=0 w=1200 h=900 scale=0", stream), CGSize(width: 1200, height: 900), "безглуздий масштаб")
        // Потік удвічі менший за екран ПК: розмір той самий, лише пікселів менше.
        XCTAssertEqual(try points("MU-AREA x=0 y=0 w=1200 h=900 screen=3840x2160 scale=150", CGSize(width: 1920, height: 1080)), CGSize(width: 800, height: 600))
    }

    /// Обрізка: кути області — рівно її пікселі за будь-якого масштабу вікна; поза картинкою — притиснуто до області.
    func testCroppedPointer() throws {
        let stream = CGSize(width: 2560, height: 1664), crop = CGRect(x: 640, y: 120, width: 1280, height: 900)
        for scale in [1.0, 1.25, 1.5, 0.5] {
            let view = CGSize(width: crop.width / 2 * scale, height: crop.height / 2 * scale)
            let m = PointerMapper(view: view, stream: stream, pixelsPerPoint: 2, crop: crop)
            XCTAssertEqual(m.source, crop)
            XCTAssertEqual(m.video.width / m.video.height, crop.width / crop.height, accuracy: 0.003, "пропорції області")
            let v = m.video, e: CGFloat = 0.01
            let topLeft = try XCTUnwrap(m.position(CGPoint(x: v.minX + e, y: v.minY + e)))
            let bottomRight = try XCTUnwrap(m.position(CGPoint(x: v.maxX - e, y: v.maxY - e)))
            XCTAssertEqual([topLeft.x, topLeft.y, topLeft.width, topLeft.height], [640, 120, 2560, 1664], "×\(scale)")
            XCTAssertEqual([bottomRight.x, bottomRight.y], [1919, 1019], "×\(scale)")
            let outside = try XCTUnwrap(m.position(CGPoint(x: v.maxX + 50, y: v.minY - 50)))
            XCTAssertEqual([outside.x, outside.y], [1919, 120], "поза картинкою — край області")
            XCTAssertEqual(m.streamPoint(CGPoint(x: v.midX, y: v.midY), stream: stream), StreamPoint(x: 1280, y: 570))
            XCTAssertEqual(m.streamPoint(CGPoint(x: v.maxX, y: v.maxY), stream: stream), StreamPoint(x: 1919, y: 1019))
            // Кадр потоку: область лягає рівно на картинку.
            let f = m.streamFrame, k = v.width / crop.width
            XCTAssertEqual(f.minX + crop.minX * k, v.minX, accuracy: 0.001)
            XCTAssertEqual(f.minY + crop.minY * (v.height / crop.height), v.minY, accuracy: 0.001)
            XCTAssertEqual(f.width, stream.width * k, accuracy: 0.001)
        }
        // Вікно програми 1000×600 точок у масштабі Windows 100/125/150 % на різних екранах; потік — 2560×1664 і 1920×1080.
        // Кут вікна на ПК → рядок утиліти → кут картинки на Mac → піксель ПК (як рахує Sunshine): не далі пікселя потоку.
        for percent in [1.0, 1.25, 1.5] {
            for screen in [CGSize(width: 1920, height: 1080), CGSize(width: 2560, height: 1664), CGSize(width: 3840, height: 2160)] {
                for stream in [CGSize(width: 2560, height: 1664), CGSize(width: 1920, height: 1080)] {
                    let area = CGRect(x: 101, y: 53, width: 1000 * percent, height: 600 * percent)
                    let text = StreamCrop.text(area, stream: screen), name = "\(percent) \(screen) → \(stream)"
                    let crop = try StreamCrop.parse(text, stream: stream).get()
                    let m = PointerMapper(view: CGSize(width: 1111, height: 777), stream: stream, pixelsPerPoint: 2, crop: crop), v = m.video
                    let k = min(stream.width / screen.width, stream.height / screen.height)
                    let bars = CGPoint(x: (stream.width - screen.width * k) / 2, y: (stream.height - screen.height * k) / 2)
                    for (p, corner) in [(CGPoint(x: v.minX + 0.001, y: v.minY + 0.001), CGPoint(x: area.minX, y: area.minY)),
                                        (CGPoint(x: v.maxX - 0.001, y: v.maxY - 0.001), CGPoint(x: area.maxX - 1, y: area.maxY - 1))] {
                        let hit = try XCTUnwrap(m.position(p)), pixel = max(1, 1 / k) + 0.001
                        XCTAssertEqual((CGFloat(hit.x) - bars.x) / k, corner.x, accuracy: pixel, name)
                        XCTAssertEqual((CGFloat(hit.y) - bars.y) / k, corner.y, accuracy: pixel, name)
                    }
                }
            }
        }
        let whole = PointerMapper(view: CGSize(width: 1280, height: 832), stream: stream, pixelsPerPoint: 2)
        XCTAssertEqual(whole.streamFrame, whole.video, "без обрізки — увесь кадр")
        XCTAssertEqual(whole.position(CGPoint(x: 640, y: 416))?.width, 1280, "без обрізки — як було, у точках картинки")
        let bad = PointerMapper(view: CGSize(width: 1280, height: 832), stream: stream, crop: CGRect(x: 9000, y: 0, width: 10, height: 10))
        XCTAssertFalse(bad.isCropped, "область поза потоком — увесь стіл")
    }

    /// Файли з Finder: команди від Mac Utils і події для неї (контракт pc-files-1221/plan.md §6).
    func testFilesCommands() {
        XCTAssertEqual(command(#"{"cmd":"files-target","session":7,"on":true,"text":"Відпустіть: 3 файли в «Звіти»"}"#),
                       .filesTarget(on: true, text: "Відпустіть: 3 файли в «Звіти»", session: 7))
        XCTAssertEqual(command(#"{"cmd":"files-target","session":7,"on":false}"#), .filesTarget(on: false, text: nil, session: 7))
        XCTAssertEqual(command(#"{"cmd":"files-progress","session":7,"text":"2 з 3","fraction":1.7,"cancel":true}"#),
                       .filesProgress(text: "2 з 3", fraction: 1, cancel: true, session: 7))
        XCTAssertEqual(command(#"{"cmd":"files-progress","session":7,"text":null}"#), .filesProgress(text: nil, fraction: nil, cancel: false, session: 7))
    }

    func testFilesEvents() throws {
        let enter = json(.filesDrag(phase: .enter, count: 3, point: StreamPoint(x: 1234, y: 567)), session: 7)
        XCTAssertEqual(enter["event"] as? String, "files-drag")
        XCTAssertEqual(enter["phase"] as? String, "enter")
        XCTAssertEqual(enter["count"] as? Int, 3)
        XCTAssertEqual(enter["session"] as? Int, 7)
        XCTAssertEqual(enter["point"] as? [String: Int], ["x": 1234, "y": 567])
        let exit = String(decoding: ControlEvent.filesDrag(phase: .exit, count: 3, point: nil).line(session: 7), as: UTF8.self)
        XCTAssertTrue(exit.contains(#""point":null"#), "поза картинкою — явний null: \(exit)")
        let dropped = ControlEvent.filesDropped(["/Volumes/Диск/Desktop/Звіт.xlsx", "/Volumes/Диск/Desktop/Фото", "/Volumes/Диск/Desktop/Звіт.xlsx"], point: nil, session: 7)
        XCTAssertEqual(dropped, .filesDropped(paths: ["/Volumes/Диск/Desktop/Звіт.xlsx", "/Volumes/Диск/Desktop/Фото"], point: nil, truncated: false), "без повторів, у порядку")
        let line = String(decoding: dropped.line(session: 7), as: UTF8.self)
        XCTAssertTrue(line.contains(#""paths":["/Volumes/Диск/Desktop/Звіт.xlsx","/Volumes/Диск/Desktop/Фото"]"#), line)
        XCTAssertTrue(line.contains(#""truncated":false"#) && line.contains(#""point":null"#), line)
        XCTAssertEqual(json(.filesCancel, session: 7)["event"] as? String, "files-cancel")
    }

    /// Рядок не довший за межу Mac Utils: що не влізло, не шлеться, і стоїть `truncated`.
    func testDroppedLineFitsTheLimit() {
        let many = (0..<5000).map { "/Volumes/Диск/Фото/знімок-\($0).heic" }
        guard case let .filesDropped(paths, _, truncated) = ControlEvent.filesDropped(many, point: StreamPoint(x: 1, y: 2), session: 123_456) else { return XCTFail() }
        XCTAssertTrue(truncated)
        XCTAssertEqual(paths, Array(many.prefix(paths.count)))
        let line = ControlEvent.filesDropped(paths: paths, point: StreamPoint(x: 1, y: 2), truncated: true).line(session: 123_456)
        XCTAssertLessThanOrEqual(line.count, ControlEvent.lineLimit)
        XCTAssertGreaterThan(line.count, ControlEvent.lineLimit - 200, "влазить стільки, скільки можна")
    }

    func testStreamPoint() {
        let m = PointerMapper(view: CGSize(width: 1000, height: 700), stream: CGSize(width: 2560, height: 1600))  // смуги зверху й знизу
        XCTAssertEqual(m.streamPoint(CGPoint(x: 500, y: 350), stream: CGSize(width: 2560, height: 1600)), StreamPoint(x: 1280, y: 800))
        XCTAssertEqual(m.streamPoint(CGPoint(x: 0, y: m.video.minY), stream: CGSize(width: 2560, height: 1600)), StreamPoint(x: 0, y: 0))
        XCTAssertEqual(m.streamPoint(CGPoint(x: 1000, y: m.video.maxY), stream: CGSize(width: 2560, height: 1600)), StreamPoint(x: 2559, y: 1599))
        XCTAssertNil(m.streamPoint(CGPoint(x: 500, y: m.video.minY - 5), stream: CGSize(width: 2560, height: 1600)), "чорна смуга")
    }

    func testEvents() {
        XCTAssertEqual(json(.hello)["version"] as? Int, 1)
        XCTAssertEqual(json(.state(.pairing(pin: "0417")))["pin"] as? String, "0417")
        let failed = json(.state(.ended(.failed(.wrongPIN))))
        XCTAssertEqual(failed["state"] as? String, "ended")
        XCTAssertEqual(failed["reason"] as? String, "wrong-pin")
        XCTAssertNotNil(failed["message"])
        XCTAssertNil(json(.state(.streaming))["pin"])
        XCTAssertFalse(ControlEvent.state(.ended(.failed(.hostError(5, "a\nb")))).line.contains(0x0A), "подія — рівно один рядок")
        XCTAssertEqual(json(.notice("ПК не закрив сеанс")) as NSDictionary, ["event": "notice", "message": "ПК не закрив сеанс"])
        XCTAssertEqual(json(.closed) as NSDictionary, ["event": "closed"])
        let numbered = try? JSONSerialization.jsonObject(with: ControlEvent.state(.streaming).line(session: 4)) as? NSDictionary
        XCTAssertEqual(numbered, ["event": "state", "state": "streaming", "session": 4])
        XCTAssertNil((try? JSONSerialization.jsonObject(with: ControlEvent.hello.line(session: 4)) as? [String: Any])?["session"])
        XCTAssertEqual(command(#"{"cmd":"connect","host":"pc","id":9}"#), .connect(host: "pc", settings: StreamSettings(), id: 9))
        XCTAssertEqual(command(#"{"cmd":"lock"}"#), .lock)
        XCTAssertEqual(json(.disconnectRequested) as NSDictionary, ["event": "disconnect-requested"])
    }

    func testLineBuffer() {
        var buffer = LineBuffer(limit: 10)
        XCTAssertEqual(buffer.append(Data("ab".utf8)), [])
        XCTAssertEqual(buffer.append(Data("c\nde\n\nf".utf8)), [Data("abc".utf8), Data("de".utf8)])
        XCTAssertEqual(buffer.append(Data("\n".utf8)), [Data("f".utf8)])
        XCTAssertEqual(buffer.append(Data("0123456789ABC".utf8)), [])
        XCTAssertEqual(buffer.append(Data("DEF\nok\n".utf8)), [Data("ok".utf8)], "надто довгий рядок пропущено цілком")
    }
}

final class HostReplyTests: XCTestCase {
    private func reply(_ xml: String) throws -> HostReply { try HostReply(Data(xml.utf8)) }

    func testServerInfo() throws {
        let busy = #"<?xml version="1.0"?><root status_code="200"><hostname>ПК</hostname><appversion>7.1.431.-1</appversion><HttpsPort>47984</HttpsPort><ServerCodecModeSupport>2163457</ServerCodecModeSupport><PairStatus>1</PairStatus><currentgame>42</currentgame><state>SUNSHINE_SERVER_BUSY</state></root>"#
        var info = try ServerInfo(reply(busy))
        XCTAssertEqual([info.name, info.appVersion], ["ПК", "7.1.431.-1"])
        XCTAssertEqual([info.currentGame, Int(info.codecModes), Int(info.httpsPort)], [42, 2163457, 47984])
        XCTAssertTrue(info.paired)
        info = try ServerInfo(reply(busy.replacingOccurrences(of: "_BUSY", with: "_FREE")))
        XCTAssertEqual(info.currentGame, 0, "вільний ПК: currentgame не має значення")
        XCTAssertThrowsError(try ServerInfo(reply(#"<root status_code="200"><hostname>x</hostname></root>"#)))
    }

    func testErrors() {
        XCTAssertThrowsError(try reply(#"<root status_code="401" status_message="not authorized"/>"#)) {
            XCTAssertEqual($0 as? HostReply.Failure, .init(code: 401, message: "not authorized"))
        }
        for bad in ["", "<html>", "<root></root>", #"<root status_code="200"><a>"#] { XCTAssertThrowsError(try reply(bad), bad) }
    }

    /// Усе, що ПК може написати у відповідях, показується чи йде далі лише перевіреним.
    func testHostileValues() throws {
        func info(_ fields: String) throws -> ServerInfo { try ServerInfo(reply("<root status_code=\"200\"><appversion>7.1.431.-1</appversion>\(fields)</root>")) }
        XCTAssertEqual(try info("<hostname>a\nb&#x202E;c</hostname>").name, "a b c", "без переведень рядка й невидимих символів")
        XCTAssertEqual(try info("<hostname>\(String(repeating: "x", count: 100_000))</hostname>").name.count, 100)
        for port in ["0", "-1", "65536", "99999999999999999999", "abc", ""] { XCTAssertEqual(try info("<HttpsPort>\(port)</HttpsPort>").httpsPort, 47984, port) }
        for modes in ["-9223372036854775808", "9223372036854775807", "99999999999999999999", "x"] { _ = try info("<ServerCodecModeSupport>\(modes)</ServerCodecModeSupport>") }
        XCTAssertEqual(try info("<state>SUNSHINE_SERVER_BUSY</state><currentgame>99999999999999999999</currentgame>").currentGame, 0)
        XCTAssertEqual(try info("<GfeVersion>1.2\r\nX: y</GfeVersion>").gfeVersion, "")
        for version in ["7.1\r\nX: y", "seven", "7.1.431.-1.5", String(repeating: "9", count: 50)] {
            XCTAssertThrowsError(try ServerInfo(reply("<root status_code=\"200\"><appversion>\(version)</appversion></root>")), version)
        }
        XCTAssertThrowsError(try reply("<root status_code=\"5\" status_message=\"a&#10;b\(String(repeating: "c", count: 5000))\"/>")) {
            let message = ($0 as? HostReply.Failure)?.message ?? ""
            XCTAssertTrue(message.hasPrefix("a b") && message.count <= 200, message)
        }
        XCTAssertEqual(try reply(#"<root status_code="200"><App><ID>-1</ID></App><App><ID>0</ID></App><App><ID>99999999999</ID></App></root>"#).apps, [])
        XCTAssertThrowsError(try reply(#"<root status_code="200">"# + String(repeating: "<a>", count: 100_000)), "глибокий XML")
    }

    func testSessionURL() throws {
        func url(_ text: String) throws -> String? { try ServerInfo.sessionURL(reply("<root status_code=\"200\"><sessionUrl0>\(text)</sessionUrl0></root>")) }
        XCTAssertNil(try url(""))
        for good in ["rtsp://192.0.2.1:48010", "rtspenc://[2001:db8::1]:48010"] { XCTAssertEqual(try url(good), good) }
        for bad in ["http://192.0.2.1:1", "rtsp://a b:1", "rtsp://a:1&#13;&#10;X: y", "rtsp://" + String(repeating: "a", count: 300)] { XCTAssertThrowsError(try url(bad), bad) }
    }

    func testApps() throws {
        let apps = try reply(#"<root status_code="200"><App><AppTitle>Гра &amp; Ко</AppTitle><ID>7</ID></App><App><AppTitle/><ID>9</ID></App><App><AppTitle>без ID</AppTitle></App><App><AppTitle>Desktop</AppTitle><ID>1</ID></App></root>"#).apps
        XCTAssertEqual(apps, [HostApp(id: 7, title: "Гра & Ко"), HostApp(id: 9, title: ""), HostApp(id: 1, title: "Desktop")])
        XCTAssertEqual(HostApp.find("", in: apps)?.id, 1)
        XCTAssertEqual(HostApp.find("desktop", in: apps)?.id, 1)
        XCTAssertNil(HostApp.find("Steam", in: apps))
        XCTAssertNil(HostApp.find("", in: []))
    }

    func testHTTP() throws {
        func body(_ raw: String) throws -> String { String(decoding: try HTTPReply(raw: Data(raw.utf8)).body, as: UTF8.self) }
        XCTAssertEqual(try body("HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nabcd"), "abc")
        XCTAssertEqual(try body("HTTP/1.1 200 OK\r\n\r\nrest"), "rest")
        XCTAssertEqual(try body("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2;x=1\r\nde\r\n0\r\n\r\n"), "abcde")
        XCTAssertEqual(try HTTPReply(raw: Data("HTTP/1.0 404 Not Found\r\n\r\n".utf8)).status, 404)
        for bad in ["", "HTTP/1.1 200 OK", "SSH-2.0\r\n\r\n", "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nabc",
                    "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nff\r\nabc\r\n", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n",
                    "HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\nabc", "HTTP/1.1 200 OK\r\nContent-Length: 9223372036854775807\r\n\r\nabc",
                    "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n7fffffffffffffff\r\nabc\r\n", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n-5\r\nabc\r\n"] {
            XCTAssertThrowsError(try body(bad), bad)
        }
    }

    /// Уперше — рідна роздільність панелі, а не масштабована macOS.
    func testNativeMode() {
        let modes = [NativeMode.Mode(width: 3420, height: 2224, flags: 0), NativeMode.Mode(width: 2560, height: 1664, flags: 0x0200_0003),
                     NativeMode.Mode(width: 1710, height: 1112, flags: 0)]
        XCTAssertEqual(NativeMode.pick(modes)?.width, 2560)
        XCTAssertEqual(NativeMode.pick(modes)?.height, 1664)
        XCTAssertNil(NativeMode.pick([NativeMode.Mode(width: 1920, height: 1080, flags: 0), NativeMode.Mode(width: 6016, height: 3384, flags: 0)]),
                     "без позначки — не найбільший буфер HiDPI, а пікселі екрана")
        XCTAssertEqual(NativeMode.pick([NativeMode.Mode(width: 2561, height: 1665, flags: 0x0200_0000)])?.width, 2560, "сторони парні")
        XCTAssertNil(NativeMode.pick([]))
    }

    func testLaunchQuery() {
        var settings = StreamSettings()
        settings.width = 2560
        settings.height = 1664
        let query = LaunchRequest.query(appID: 5, settings: settings, surroundInfo: 196_610, key: Data([0x0A, 0xFF]), iv: Data([0xFF, 0xFF, 0xFF, 0xFE, 1, 2]), extra: "&corever=1")
        // Рядок Moonlight-qt для Sunshine з типовими налаштуваннями: SOPS увімкнено, звук на Mac, без HDR і геймпадів.
        XCTAssertEqual(query, "appid=5&mode=2560x1664x60&additionalStates=1&sops=1&rikey=0aff&rikeyid=-2&localAudioPlayMode=0"
                       + "&surroundAudioInfo=196610&remoteControllersBitmap=0&gcmap=0&gcpersist=0&corever=1")
    }

    func testAddress() {
        XCTAssertEqual(HostAddress(" pc.local ")?.host, "pc.local")
        XCTAssertEqual(HostAddress("pc:1234")?.port, 1234)
        XCTAssertEqual(HostAddress("192.0.2.5")?.port, 47989)
        XCTAssertEqual(HostAddress("[2001:db8::1]:99")?.port, 99)
        XCTAssertEqual(HostAddress("2001:db8::1")?.host, "2001:db8::1")
        for bad in ["", " ", "pc:", "pc:0", "pc:99999", "a b", "pc/../x", "pc?x=1", "-oProxy", "pc\r\nHost: x", "[::1"] { XCTAssertNil(HostAddress(bad), bad) }
        XCTAssertTrue(HostAddress("100.64.0.1")!.isTailscale)
        XCTAssertTrue(HostAddress("pc.example.ts.net")!.isTailscale)
        XCTAssertFalse(HostAddress("100.128.0.1")!.isTailscale)
        XCTAssertFalse(HostAddress("192.168.1.2")!.isTailscale)
    }
}

final class MediaTests: XCTestCase {
    func testAnnexB() {
        let data = Data([0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 0, 0, 3, 4])
        XCTAssertEqual(AnnexB.split(data), [Data([0x67, 1, 2]), Data([0x68, 3]), Data([0x65, 0, 0, 3, 4])])
        XCTAssertEqual(AnnexB.lengthPrefixed(Data([0, 0, 1, 9, 8])), Data([0, 0, 0, 2, 9, 8]))
        XCTAssertEqual(AnnexB.split(Data()), [])
        XCTAssertEqual(AnnexB.split(Data([1, 2, 3])), [], "без коду початку блоків немає")
        XCTAssertEqual(AnnexB.split(Data([0, 0, 1])), [])
    }

    func testPointer() {
        // Вікно ширше за картинку: поля ліворуч і праворуч.
        let m = PointerMapper(view: CGSize(width: 2000, height: 1000), stream: CGSize(width: 1600, height: 1000))
        XCTAssertEqual(m.video, CGRect(x: 200, y: 0, width: 1600, height: 1000))
        XCTAssertEqual(m.position(CGPoint(x: 1000, y: 500)), .init(x: 800, y: 500, width: 1600, height: 1000))
        XCTAssertEqual(m.position(CGPoint(x: 0, y: -50)), .init(x: 0, y: 0, width: 1600, height: 1000))
        XCTAssertEqual(m.position(CGPoint(x: 9999, y: 9999)), .init(x: 1599, y: 999, width: 1600, height: 1000))
        XCTAssertFalse(m.contains(CGPoint(x: 100, y: 10)))
        XCTAssertNil(PointerMapper(view: .zero, stream: CGSize(width: 1, height: 1)).position(.zero))
    }

    func testScroll() {
        var s = ScrollAccumulator()
        var total = 0
        for _ in 0..<400 { total += Int(s.add(dx: 0, dy: 0.1, precise: true).y) }
        XCTAssertEqual(total, 120, accuracy: 1, "повільний рух не губиться")
        XCTAssertEqual(s.add(dx: 0, dy: 10, precise: false).y, 120, "колесо — не більше поділки за подію")
        XCTAssertEqual(s.add(dx: 1, dy: 0, precise: false).x, -120)
        XCTAssertEqual(s.add(dx: .nan, dy: .infinity, precise: true).y, 0)
    }

    func testStats() {
        var meter = StatsMeter(now: 0)
        _ = meter.snapshot(now: 0, rttMs: nil, bytes: .max - 99)
        for n in Int32(1)...60 where n != 30 { meter.received(frame: n); meter.decoded(seconds: 0.004) }
        let stats = meter.snapshot(now: 1, rttMs: 24, bytes: 124_900)
        XCTAssertEqual(stats.fps, 59, accuracy: 0.01)
        XCTAssertEqual(stats.lossPercent, 100.0 / 60, accuracy: 0.01)
        XCTAssertEqual(stats.decodeMs, 4, accuracy: 0.01)
        XCTAssertEqual(stats.mbps, 1, accuracy: 0.01, "лічильник байтів перейшов через нуль")
        XCTAssertEqual(stats.line, "59 к/с · 24 мс · втрати 2 %")
        XCTAssertEqual(meter.snapshot(now: 2, rttMs: nil, bytes: 124_900).line, "0 к/с · втрати 0 %")
    }

    /// Номер кадру — число від ПК. Раніше пара `0x7FFFFFFF`, `0x80000000` зупиняла програму.
    func testAnyFrameNumberIsSafe() {
        func lost(_ frames: [Int32]) -> Int {
            var meter = StatsMeter(now: 0)
            frames.forEach { meter.received(frame: $0) }
            for _ in 0..<1000 { meter.decoded(seconds: 0) }
            let percent = meter.snapshot(now: 1, rttMs: nil, bytes: 0).lossPercent
            return Int((1000 * percent / (100 - percent)).rounded())
        }
        XCTAssertEqual(lost([.max, .min, .min + 1]), 0, "лічильник перейшов через межу — кадри йдуть підряд")
        XCTAssertEqual(lost([.max - 1, .min + 1]), 2)
        XCTAssertEqual(lost([1, .max]), 1000, "один стрибок — не більше 1000")
        XCTAssertEqual(lost([5, 4, 5, 6]), 0, "старий номер не рахується")
        let edges: [Int32] = [.min, .min + 1, -1, 0, 1, .max - 1, .max]
        for a in edges { for b in edges { for c in edges { _ = lost([a, b, c]) } } }
    }

    func testAudioQueue() {
        var queue = AudioQueue(channels: 2, prebuffer: 4, target: 6, limit: 10)
        func push(_ frames: Int, from: Int) { (0..<frames * 2).map { Float(from + $0 / 2) }.withUnsafeBufferPointer { queue.push($0) } }
        func pull(_ frames: Int) -> [Float] {
            var out = [Float](repeating: -1, count: frames * 2)
            out.withUnsafeMutableBufferPointer { queue.pull(into: $0) }
            return stride(from: 0, to: out.count, by: 2).map { out[$0] }
        }
        push(2, from: 1)
        XCTAssertEqual(pull(2), [0, 0], "чекає на запас")
        push(2, from: 3)
        XCTAssertEqual(pull(3), [1, 2, 3])
        XCTAssertEqual(pull(2), [4, 0], "бракує — тиша")
        push(8, from: 10)
        push(4, from: 18)
        XCTAssertEqual(queue.frames, 6, "накопичилося забагато — старе викинуто")
        XCTAssertEqual(pull(6), [16, 17, 18, 19, 20, 21])
    }

    func testMouseCapture() {
        var mouse = MouseCapture()
        XCTAssertFalse(mouse.isEnabled, "уперше вимкнено: повний екран сам не захоплює")
        mouse.windowReady(fullScreen: true, canCapture: true)
        XCTAssertFalse(mouse.isCaptured, "вимкнено — і на весь екран ні")
        XCTAssertFalse(mouse.click(fullScreen: true, canCapture: true))
        XCTAssertFalse(mouse.click(fullScreen: false, canCapture: true), "звичайне клацання")

        mouse = MouseCapture(enabled: true)
        mouse.windowReady(fullScreen: true, canCapture: false)
        XCTAssertFalse(mouse.isCaptured, "немає фокуса чи картинки")
        mouse.windowReady(fullScreen: false, canCapture: true)
        XCTAssertFalse(mouse.isCaptured, "у вікні само не захоплює — лише клацанням")
        mouse.windowReady(fullScreen: true, canCapture: true)
        XCTAssertTrue(mouse.isCaptured, "увімкнено — на весь екран одразу")
        XCTAssertFalse(mouse.click(fullScreen: true, canCapture: true), "уже захоплено — клацання йде на ПК")
        mouse.toggle(canCapture: true)
        XCTAssertFalse(mouse.isCaptured || mouse.isEnabled, "⌃⌥⇧M вимикає")
        mouse.windowReady(fullScreen: true, canCapture: true)
        XCTAssertFalse(mouse.isCaptured, "вимкнули самі — після повернення не захоплює")
        mouse.toggle(canCapture: false)
        XCTAssertTrue(mouse.isEnabled && !mouse.isCaptured, "увімкнули без фокуса — захопить, коли повернеться")
        mouse.windowReady(fullScreen: true, canCapture: true)
        XCTAssertTrue(mouse.isCaptured)
        mouse.release()
        XCTAssertTrue(mouse.isEnabled, "втрата фокуса вибору не змінює")
        mouse.toggle(canCapture: true)
        XCTAssertFalse(mouse.isCaptured || mouse.isEnabled, "увімкнено, але ще не захоплено (вікно до клацання) — ⌃⌥⇧M вимикає")
        mouse.toggle(canCapture: true)
        XCTAssertTrue(mouse.isCaptured && mouse.isEnabled, "вимкнено — ⌃⌥⇧M вмикає й захоплює")
        mouse.release()
        XCTAssertFalse(mouse.click(fullScreen: false, canCapture: false))
        XCTAssertTrue(mouse.click(fullScreen: false, canCapture: true))

        mouse.suspend()
        XCTAssertTrue(mouse.isSuspended && !mouse.isCaptured)
        mouse.windowReady(fullScreen: true, canCapture: true)
        XCTAssertFalse(mouse.isCaptured, "курсор у macOS: фокус і зміна вікна його не забирають")
        mouse.release()
        mouse.windowReady(fullScreen: true, canCapture: true)
        XCTAssertTrue(mouse.isCaptured && !mouse.isSuspended)
        mouse.release()
        mouse.suspend()
        XCTAssertFalse(mouse.isSuspended, "вільний курсор віддавати нема чого")
    }

    func testMouseWatch() {
        var watch = MouseWatch(moves: 10, received: 5)
        XCTAssertFalse(watch.isLost(moves: 10, received: 5, overlays: [9]), "список ще не прочитано")
        watch.saw([7])
        watch.saw([7, 8])
        XCTAssertFalse(watch.isLost(moves: 10, received: 5, overlays: [7]), "миша стоїть")
        XCTAssertFalse(watch.isLost(moves: 90, received: 6, overlays: [7]), "події зливаються, але доходять")
        XCTAssertFalse(watch.isLost(moves: 95, received: 6, overlays: []), "одна подія ще в черзі")
        XCTAssertFalse(watch.isLost(moves: 99, received: 7, overlays: []))
        XCTAssertFalse(watch.isLost(moves: 110, received: 7, overlays: []))
        XCTAssertTrue(watch.isLost(moves: 120, received: 7, overlays: []), "рухи йдуть повз вікно")
        XCTAssertTrue(watch.isCovered(by: [7, 8]), "нове вікно поверх нашого")
        XCTAssertFalse(watch.isCovered(by: [7]))
    }

    func testReleaseLiftedKeys() {
        var keys = KeyTranslator()
        _ = keys.keyDown(13, mods: [])            // W
        _ = keys.keyDown(0, mods: [])             // A
        _ = keys.flagsChanged(56, mods: .shift, time: 0)
        XCTAssertEqual(keys.releaseLifted(isDown: { $0 == 13 }, mods: .shift), [.release(PCKey(0x41))], "A відпустили, W і ⇧ тримають")
        XCTAssertEqual(keys.releaseLifted(isDown: { $0 == 13 }, mods: .shift), [])
        XCTAssertEqual(keys.releaseLifted(isDown: { _ in false }, mods: []), [.release(PCKey(0x57)), .release(.shift)])
        XCTAssertTrue(keys.isIdle)
    }

    func testSystemOverlays() {
        let frame = CGRect(x: 0, y: 0, width: 1710, height: 1112), dock: Int32 = 50, other: Int32 = 60
        func w(_ n: Int, _ owner: Int32, _ bounds: CGRect, layer: Int = 20, alpha: Double = 1) -> MouseWatch.Window {
            MouseWatch.Window(number: n, owner: owner, layer: layer, alpha: alpha, bounds: bounds)
        }
        let windows = [
            w(1, dock, frame),                                                     // Mission Control
            w(2, dock, CGRect(x: 1310, y: 0, width: 400, height: 1112)),          // Центр сповіщень
            w(3, dock, frame, alpha: 0),                                           // прозоре, лишилося після Mission Control
            w(4, dock, CGRect(x: 300, y: 1030, width: 1100, height: 80)),         // смуга Dock
            w(5, dock, CGRect(x: 1310, y: 40, width: 380, height: 90)),           // банер сповіщення
            w(6, dock, CGRect(x: 1710, y: 0, width: 2560, height: 1440)),         // інший монітор
            w(7, dock, frame, layer: -2147483624),                                 // шпалери
            w(8, other, frame),                                                    // чужа програма
        ]
        XCTAssertEqual(MouseWatch.overlays(windows, owners: [dock], over: frame), [1, 2])
    }

    /// Картинку закрило звичайне вікно іншої програми (⌘Tab у браузер); оверлеї, Dock, напівпрозоре, своє, інший
    /// монітор, невелике вікно — ні.
    func testPictureCoveredByOtherApp() {
        let frame = CGRect(x: 0, y: 0, width: 1710, height: 1112), own: Int32 = 7, other: Int32 = 8
        func w(_ owner: Int32, _ bounds: CGRect, layer: Int = 0, alpha: Double = 1) -> MouseWatch.Window {
            MouseWatch.Window(number: 1, owner: owner, layer: layer, alpha: alpha, bounds: bounds)
        }
        let browser = CGRect(x: 0, y: 37, width: 1710, height: 1000)
        XCTAssertTrue(MouseWatch.covered([w(other, browser)], except: own, over: frame))
        XCTAssertFalse(MouseWatch.covered([w(other, frame, layer: 2000)], except: own, over: frame), "оверлей скриншота")
        XCTAssertFalse(MouseWatch.covered([w(other, CGRect(x: 0, y: 0, width: 1710, height: 37), layer: 24)], except: own, over: frame), "рядок меню")
        XCTAssertFalse(MouseWatch.covered([w(other, browser, alpha: 0.2)], except: own, over: frame))
        XCTAssertFalse(MouseWatch.covered([w(own, browser)], except: own, over: frame), "своє вікно")
        XCTAssertFalse(MouseWatch.covered([w(other, CGRect(x: 1710, y: 0, width: 2560, height: 1440))], except: own, over: frame), "інший монітор")
        XCTAssertFalse(MouseWatch.covered([w(other, CGRect(x: 100, y: 100, width: 600, height: 400))], except: own, over: frame), "невелике вікно")
        let left = CGRect(x: 0, y: 0, width: 1710 * 0.4, height: 1112), right = CGRect(x: 1710 * 0.6, y: 0, width: 1710 * 0.4, height: 1112)
        XCTAssertTrue(MouseWatch.covered([w(other, left), w(9, right)], except: own, over: frame), "два по 40 % поруч — разом 80 %")
        XCTAssertFalse(MouseWatch.covered([w(other, left), w(9, left)], except: own, over: frame), "два по 40 % одне на одному — 40 %")
        // Гістерезис: «є вікна» — і невелике вікно; системний скриншот (screencaptureui) не рахується зовсім.
        let small = MouseWatch.coverage([w(other, CGRect(x: 100, y: 100, width: 300, height: 200))], except: [own], over: frame)
        XCTAssertTrue(small.any)
        XCTAssertFalse(small.covers)
        XCTAssertEqual(MouseWatch.coverage([], except: [own], over: frame), .none)
        let screencapture: Int32 = 11
        XCTAssertEqual(MouseWatch.coverage([w(screencapture, frame)], except: [own, screencapture], over: frame), .none)
        // Вікно 1000×700 pt: 66 % екрана 1280×832 і 37 % 1710×1112 (сітка 24×24 — наближено).
        let medium = [w(other, CGRect(x: 0, y: 0, width: 1000, height: 700))]
        XCTAssertTrue(MouseWatch.coverage(medium, except: [own], over: CGRect(x: 0, y: 0, width: 1280, height: 832)).covers)
        XCTAssertFalse(MouseWatch.coverage(medium, except: [own], over: frame).covers)
    }

    func testWarpOnlyNearTheEdges() {
        let window = CGRect(x: 100, y: 0, width: 1600, height: 1000)
        XCTAssertFalse(MouseCapture.needsWarp(CGPoint(x: 800, y: 400), in: window))
        for point in [CGPoint(x: 100, y: 0), CGPoint(x: 900, y: 980), CGPoint(x: 5000, y: 500)] { XCTAssertTrue(MouseCapture.needsWarp(point, in: window)) }
    }

    func testMouseDelta() {
        var delta = MouseDelta()
        var sum = 0
        for _ in 0..<10 { sum += Int(delta.add(dx: 0.3, dy: 0).x) }
        XCTAssertEqual(sum, 3, accuracy: 1, "повільний рух не губиться")
        let big = delta.add(dx: 1e9, dy: -1e9)
        XCTAssertEqual([big.x, big.y], [32767, -32767])
        let bad = delta.add(dx: .nan, dy: .infinity)
        XCTAssertEqual([bad.x, bad.y], [0, 0])
    }

    func testLaunchPlan() {
        var settings = StreamSettings()
        let wanted = LaunchedMode(appID: 5, settings: settings)
        XCTAssertEqual(LaunchPlan.choose(currentGame: 0, wanted: wanted, launched: wanted), .launch, "на ПК нічого не відкрито")
        XCTAssertEqual(LaunchPlan.choose(currentGame: 5, wanted: wanted, launched: wanted), .resume)
        XCTAssertEqual(LaunchPlan.choose(currentGame: 5, wanted: wanted, launched: nil), .ask, "запустив інший клієнт — спитати")
        XCTAssertEqual(LaunchPlan.choose(currentGame: 9, wanted: wanted, launched: nil), .launch, "чужу програму не закриваємо")
        settings.fps = 120
        XCTAssertEqual(LaunchPlan.choose(currentGame: 5, wanted: LaunchedMode(appID: 5, settings: settings), launched: wanted), .restart)
        settings.fps = 60
        settings.bitrateKbps = 5000
        XCTAssertEqual(LaunchPlan.choose(currentGame: 5, wanted: LaunchedMode(appID: 5, settings: settings), launched: wanted), .resume, "бітрейт — не режим дисплея")
    }
}
