import AppKit
import XCTest
@testable import MUPCClipboard

/// Буфер в памяти: `changeCount` растёт на каждую запись, как у NSPasteboard.
@MainActor
final class FakePasteboard: PCPasteboard {
    var changeCount = 0
    var types: [String] = []
    var text: String?
    var png: Data?
    var reads = 0

    func copy(_ text: String, types extra: [String] = []) { changeCount += 1; self.text = text; png = nil; types = ["public.utf8-plain-text"] + extra }
    func copyImage(_ data: Data) { changeCount += 1; png = data; text = nil; types = ["public.png"] }
    func copyFile() { changeCount += 1; text = "/Users/x/a.pdf"; types = ["public.file-url", "public.utf8-plain-text"] }

    func readText() -> String? { reads += 1; return text }
    func readImagePNG() -> (png: Data, width: Int, height: Int)? { reads += 1; return png.map { ($0, 2, 2) } }
    func write(text: String) -> Int { copy(text, types: [PCClipRules.ownType]); return changeCount }
    func write(png: Data) -> Int? { copyImage(png); types.append(PCClipRules.ownType); return changeCount }
}

@MainActor
final class PCClipboardTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        suite = "pc-clip-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func make() -> (PCClipboardService, FakePasteboard, Box) {
        let pb = FakePasteboard()
        let s = PCClipboardService(pasteboard: pb, defaults: defaults)
        let box = Box()
        s.sendText = { text in box.sent.append(text); return box.result }
        s.sendImage = { png, _, _ in box.sent.append("png:\(png.count)"); return box.result }
        s.setSync = { on, secrets in box.syncs.append("\(on)/\(secrets)") }
        return (s, pb, box)
    }

    final class Box { var sent: [String] = []; var syncs: [String] = []; var result: String? }

    private func settle() async { for _ in 0..<5 { await Task.yield() } }

    func testWhenActiveAndClipSync() {
        XCTAssertFalse(PCClipRules.isActive(enabled: true, always: false, streamOpen: false, pcReady: true), "по умолчанию — только пока стрим")
        XCTAssertTrue(PCClipRules.isActive(enabled: true, always: false, streamOpen: true, pcReady: true))
        XCTAssertTrue(PCClipRules.isActive(enabled: true, always: true, streamOpen: false, pcReady: true))
        XCTAssertFalse(PCClipRules.isActive(enabled: true, always: true, streamOpen: true, pcReady: false), "ПК не связан или нет связи — выключено")
        XCTAssertFalse(PCClipRules.isActive(enabled: false, always: true, streamOpen: true, pcReady: true))
        let (s, _, box) = make()
        s.update(pcReady: true, streamOpen: false)
        XCTAssertEqual(box.syncs, ["false/false"], "ПК узнаёт: выключено, пароли не передавать")
        s.update(pcReady: true, streamOpen: true)
        XCTAssertTrue(s.active)
        XCTAssertEqual(box.syncs.last, "true/false")
        s.stopPollingForTests()
    }

    /// Этап ③: RDP с этого Mac переносит буфер сам — общий буфер на паузе, `clip-sync` прежний; RDP закрыли — снова работает.
    func testPausedWhileClipboardGoesViaRDP() {
        let (s, _, box) = make()
        s.update(pcReady: true, streamOpen: true)
        XCTAssertTrue(s.active)
        let syncs = box.syncs
        s.update(pcReady: true, streamOpen: true, viaRDP: true)
        XCTAssertFalse(s.active, "своё на ПК не шлём — его принесёт RDP")
        XCTAssertTrue(s.viaRDP)
        XCTAssertEqual(box.syncs, syncs, "clip-sync не меняется: ПК сам знает про RDP (§6.6)")
        s.update(pcReady: true, streamOpen: true, viaRDP: false)
        XCTAssertTrue(s.active)
        XCTAssertFalse(s.viaRDP)
        XCTAssertEqual(box.syncs, syncs, "RDP закрыли — без нового clip-sync")
        s.stopPollingForTests()
    }

    func testClassify() {
        XCTAssertEqual(PCClipKind.classify(["public.utf8-plain-text"], sendSecrets: false), .text)
        XCTAssertEqual(PCClipKind.classify(["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], sendSecrets: false), .concealed)
        XCTAssertEqual(PCClipKind.classify(["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], sendSecrets: true), .text)
        XCTAssertEqual(PCClipKind.classify(["public.file-url", "public.utf8-plain-text"], sendSecrets: false), .skip, "файлы — функция 4")
        XCTAssertEqual(PCClipKind.classify(["public.tiff"], sendSecrets: false), .image)
        XCTAssertEqual(PCClipKind.classify(["public.utf8-plain-text", PCClipRules.ownType], sendSecrets: false), .ours)
    }

    /// Много копий подряд — уходит последнее за 300 мс; что лежало до включения — не уходит.
    func testDebounceSendsLastAndIgnoresOldContent() async {
        let (s, pb, box) = make()
        pb.copy("было до включения")
        s.update(pcReady: true, streamOpen: true); s.stopPollingForTests()
        s.poll(now: t0)
        pb.copy("раз"); s.poll(now: t0.addingTimeInterval(0.1))
        pb.copy("два"); s.poll(now: t0.addingTimeInterval(0.2))
        pb.copy("три"); s.poll(now: t0.addingTimeInterval(0.3))
        s.poll(now: t0.addingTimeInterval(0.55))
        await settle()
        XCTAssertEqual(box.sent, [])
        s.poll(now: t0.addingTimeInterval(0.61))
        await settle()
        XCTAssertEqual(box.sent, ["три"])
        XCTAssertEqual(pb.reads, 1, "буфер читается один раз, после тишины")
    }

    /// Петля: пришедшее с ПК обратно не уходит (по changeCount и по хэшу).
    func testNoLoopForTextFromPC() async {
        let (s, pb, box) = make()
        s.update(pcReady: true, streamOpen: true); s.stopPollingForTests()
        XCTAssertNil(s.receiveText("с ПК"))
        s.poll(now: t0); s.poll(now: t0.addingTimeInterval(1))
        await settle()
        XCTAssertEqual(box.sent, [], "своя запись")
        pb.copy("с ПК")  // другая программа скопировала то же (без нашего типа)
        s.poll(now: t0.addingTimeInterval(2)); s.poll(now: t0.addingTimeInterval(3))
        await settle()
        XCTAssertEqual(box.sent, [], "тот же текст — по хэшу не уходит")
        XCTAssertEqual(s.recent.first?.preview, "с ПК")
    }

    func testPasswordsFilesLimitsAndScreenshotSkip() async {
        let (s, pb, box) = make()
        s.update(pcReady: true, streamOpen: true); s.stopPollingForTests()
        pb.copy("пароль", types: ["org.nspasteboard.ConcealedType"])
        s.poll(now: t0); s.poll(now: t0.addingTimeInterval(1))
        pb.copyFile()
        s.poll(now: t0.addingTimeInterval(2)); s.poll(now: t0.addingTimeInterval(3))
        pb.copy(String(repeating: "a", count: PCClipRules.maxTextBytes + 1))
        s.poll(now: t0.addingTimeInterval(4)); s.poll(now: t0.addingTimeInterval(5))
        pb.copyImage(Data(count: 10)); s.skipCurrentChange()
        s.poll(now: t0.addingTimeInterval(6)); s.poll(now: t0.addingTimeInterval(7))
        await settle()
        XCTAssertEqual(box.sent, [], "пароль, файл, больше 512 КиБ, снимок поверх Moonlight — не уходят")
        pb.copyImage(Data(count: 10))
        s.poll(now: t0.addingTimeInterval(8)); s.poll(now: t0.addingTimeInterval(9))
        await settle()
        XCTAssertEqual(box.sent, ["png:10"])
    }

    /// ПК пропал: ждёт только последнее; когда ПК вернулся — уходит оно.
    func testOnlyLastWaitsForPC() async {
        let (s, pb, box) = make()
        box.result = "not-connected"
        s.update(pcReady: true, streamOpen: true); s.stopPollingForTests()
        pb.copy("первое"); s.poll(now: t0); s.poll(now: t0.addingTimeInterval(1))
        await settle()
        pb.copy("второе"); s.poll(now: t0.addingTimeInterval(2)); s.poll(now: t0.addingTimeInterval(3))
        await settle()
        XCTAssertEqual(box.sent, ["первое", "второе"])
        s.update(pcReady: false, streamOpen: true)
        box.result = nil; box.sent = []
        s.update(pcReady: true, streamOpen: true); s.stopPollingForTests()
        await settle()
        XCTAssertEqual(box.sent, ["второе"], "только последнее")
    }

    func testReceiveWhenOffAndLimits() {
        let (s, _, _) = make()
        XCTAssertEqual(s.receiveText("x"), "off")
        s.update(pcReady: true, streamOpen: true); s.stopPollingForTests()
        XCTAssertEqual(s.receiveText(String(repeating: "a", count: PCClipRules.maxTextBytes + 1)), "too-large")
        XCTAssertNil(s.receiveText("ok"))
    }

    func testEntries() {
        XCTAssertEqual(PCClipEntry.of(.text("https://github.com/x/pull/224"), at: t0).kind, .link)
        XCTAssertEqual(PCClipEntry.of(.text("SELECT * FROM orders;\nWHERE"), at: t0).preview, "SELECT * FROM orders;")
        XCTAssertEqual(PCClipEntry.of(.image(png: Data(), width: 1920, height: 1080), at: t0).preview, "Картинка 1920×1080")
        var list: [PCClipEntry] = []
        for i in 0..<5 { list = PCClipEntry.pushed(list, PCClipEntry(kind: .text, preview: "\(i)", at: t0)) }
        XCTAssertEqual(list.map(\.preview), ["4", "3", "2"])
        XCTAssertEqual(PCClipEntry.ago(t0, now: t0.addingTimeInterval(130)), "2 мин назад")
    }

    /// Ревью #236, п. 3: размер — из заголовка PNG, без распаковки; больше 16 384 по стороне — не кладём.
    func testImageSizeFromHeader() {
        func png(_ w: Int, _ h: Int) -> Data {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            return rep.representation(using: .png, properties: [:])!
        }
        XCTAssertEqual(PCClipImage.size(png(3, 2)).map { [$0.width, $0.height] }, [3, 2])
        XCTAssertNil(PCClipImage.size(Data("не картинка".utf8)))
        // Заголовок IHDR с шириной 30 000 (без пикселей): размер читается, распаковки нет.
        var big = png(1, 1)
        big.replaceSubrange(16..<20, with: [0x00, 0x00, 0x75, 0x30])
        // CRC блока IHDR (тип + данные, байты 12..<29) — иначе ImageIO файл не примет.
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in big[12..<29] {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
        }
        crc ^= 0xFFFF_FFFF
        big.replaceSubrange(29..<33, with: [UInt8(crc >> 24), UInt8(crc >> 16 & 0xFF), UInt8(crc >> 8 & 0xFF), UInt8(crc & 0xFF)])
        XCTAssertEqual(PCClipImage.size(big)?.width, 30_000)
        let (s, _, _) = make()
        s.update(pcReady: true, streamOpen: true); s.stopPollingForTests()
        XCTAssertEqual(s.receiveImage(big), "too-large")
        XCTAssertNil(s.receiveImage(png(3, 2)))
        XCTAssertEqual(s.receiveImage(Data("не картинка".utf8)), "bad-image")
    }

    /// Ревью #238, п. 2: временный ⌘C Mac Utils (выделение для «Открыть на ПК») не уходит на ПК, после — всё как раньше.
    func testSuspendIgnoresOwnTemporaryCopy() async {
        let (s, pb, box) = make()
        s.update(pcReady: true, streamOpen: true); s.stopPollingForTests()
        _ = await s.suspend {
            pb.copy("выделение"); s.poll(now: t0)
            pb.copy("прежнее содержимое"); s.poll(now: t0.addingTimeInterval(0.1))
        }
        s.poll(now: t0.addingTimeInterval(1))
        await settle()
        XCTAssertEqual(box.sent, [], "⌘C и возврат буфера — не на ПК")
        pb.copy("новое"); s.poll(now: t0.addingTimeInterval(2)); s.poll(now: t0.addingTimeInterval(3))
        await settle()
        XCTAssertEqual(box.sent, ["новое"])
    }
}
