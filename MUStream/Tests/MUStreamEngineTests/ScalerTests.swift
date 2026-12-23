import AppKit
import CoreMedia
import CoreVideo
import VideoToolbox
import XCTest
@testable import MUStreamEngine

final class ScalerTests: XCTestCase {
    // MARK: Черга кадрів — без GPU

    /// GPU, який закінчує, коли скаже тест. Кадр «збільшено» — час показу з епохою 1.
    private final class FakeEngine: SharpScaling, @unchecked Sendable {
        var pending: [(CMSampleBuffer, @Sendable (CMSampleBuffer?) -> Void)] = []
        func scale(_ sample: CMSampleBuffer, to _: CGSize, done: @escaping @Sendable (CMSampleBuffer?) -> Void) { pending.append((sample, done)) }
        func finish(_ index: Int = 0, ok: Bool = true) {
            let (sample, done) = pending.remove(at: index)
            var time = CMSampleBufferGetPresentationTimeStamp(sample)
            time.epoch = 1
            done(ok ? ScalerTests.sample(time) : nil)
        }
    }

    private final class Shown: @unchecked Sendable {
        let lock = NSLock()
        var frames: [CMSampleBuffer] = []
        func add(_ sample: CMSampleBuffer) { lock.withLock { frames.append(sample) } }
        /// «5» — як є, «5+» — збільшений.
        var names: [String] {
            lock.withLock { frames.map { let t = CMSampleBufferGetPresentationTimeStamp($0); return "\(t.value)" + (t.epoch == 1 ? "+" : "") } }
        }
    }

    private static func sample(_ time: CMTime) -> CMSampleBuffer {
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid), out: CMSampleBuffer?
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: nil, formatDescription: nil, sampleCount: 0, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                  sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &out)
        return out!
    }

    private func make() -> (SharpScaler, FakeEngine, Shown, (ClosedRange<Int>) -> Void) {
        let engine = FakeEngine(), shown = Shown(), built = expectation(description: "GPU")
        let scaler = SharpScaler(show: { shown.add($0) }, engine: { defer { built.fulfill() }; return engine })
        let send = { (range: ClosedRange<Int>) in for n in range { scaler.frame(Self.sample(CMTime(value: Int64(n), timescale: 60))) } }
        send(1...1)
        XCTAssertEqual(shown.names, ["1"], "вимкнено — одразу як є")
        scaler.setTarget(CGSize(width: 3420, height: 2224))
        wait(for: [built], timeout: 5)
        scaler.setTarget(CGSize(width: 3420, height: 2224))  // те саме — нічого; і чекає, поки `engine` записано
        for _ in 0..<200 where engine.pending.isEmpty { send(2...2); if engine.pending.isEmpty { usleep(5000) } }
        engine.finish()
        shown.lock.withLock { shown.frames = [] }
        return (scaler, engine, shown, send)
    }

    func testFramesKeepOrderAndNeverWait() {
        let (scaler, engine, shown, send) = make()
        send(3...4)
        XCTAssertEqual(shown.names, [])
        engine.finish()
        engine.finish()
        XCTAssertEqual(shown.names, ["3+", "4+"])
        send(5...7)  // двоє на GPU, третій не чекає
        XCTAssertEqual(shown.names, ["3+", "4+", "7"])
        engine.finish()
        engine.finish()
        XCTAssertEqual(shown.names, ["3+", "4+", "7"], "старіші після новішого не показуються")
        send(8...9)
        engine.finish(1)
        engine.finish()
        XCTAssertEqual(shown.names.suffix(1), ["9+"], "навіть якщо GPU закінчив не по черзі")
        send(10...10)
        engine.finish(ok: false)
        XCTAssertEqual(shown.names.last, "10", "не вдалося — кадр як є")
        send(11...11)
        scaler.reset()
        engine.finish()
        XCTAssertEqual(shown.names.last, "10", "сеанс скінчився — запізнілого кадру немає")
        scaler.setTarget(nil)
        send(12...12)
        XCTAssertEqual(shown.names.last, "12")
        XCTAssertTrue(engine.pending.isEmpty)
    }

    /// GPU постійно не встигає: перестаємо пробувати, доки не зміниться розмір.
    func testGivesUpWhenTooSlow() {
        let (scaler, engine, shown, send) = make()
        send(3...(4 + SharpScaler.slowLimit))
        XCTAssertEqual(shown.names.count, SharpScaler.slowLimit, "жоден новий кадр не загублено")
        engine.finish()
        engine.finish()
        send(100...100)
        XCTAssertEqual(shown.names.last, "100")
        XCTAssertTrue(engine.pending.isEmpty, "більше не пробуємо")
        scaler.setTarget(CGSize(width: 3000, height: 1950))
        send(101...101)
        XCTAssertEqual(engine.pending.count, 1, "новий розмір — пробуємо знову")
        engine.finish()
    }

    // MARK: Справжній GPU

    private func buffer(_ size: CGSize, _ format: OSType, _ fill: (_ plane: Int, _ x: Int, _ y: Int) -> (UInt8, UInt8)) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), format,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &made)
        let image = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(image, [])
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        for plane in 0..<2 {
            let base = CVPixelBufferGetBaseAddressOfPlane(image, plane)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRowOfPlane(image, plane)
            for y in 0..<CVPixelBufferGetHeightOfPlane(image, plane) {
                for x in 0..<CVPixelBufferGetWidthOfPlane(image, plane) {
                    let value = fill(plane, x, y)
                    if plane == 0 { base[y * row + x] = value.0 } else { (base[y * row + 2 * x], base[y * row + 2 * x + 1]) = value }
                }
            }
        }
        return image
    }

    private func value(_ image: CVPixelBuffer, _ plane: Int, _ x: Int, _ y: Int) -> Int {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let base = CVPixelBufferGetBaseAddressOfPlane(image, plane)!.assumingMemoryBound(to: UInt8.self)
        return Int(base[y * CVPixelBufferGetBytesPerRowOfPlane(image, plane) + x * (plane + 1)])
    }

    private func engine() throws -> CubicEngine {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("немає GPU") }
        return try XCTUnwrap(CubicEngine())
    }

    private func scale(_ engine: CubicEngine, _ image: CVPixelBuffer, _ size: CGSize) throws -> CMSampleBuffer? {
        let done = expectation(description: "кадр"), shown = Shown()
        engine.scale(try XCTUnwrap(VideoDecoder.display(image, time: CMTime(value: 7, timescale: 60))), to: size) { if let out = $0 { shown.add(out) }; done.fulfill() }
        wait(for: [done], timeout: 20)
        return shown.frames.first
    }

    func testScalesColorsAndKeepsAttachments() throws {
        let engine = try engine()
        for format in [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_444YpCbCr8BiPlanarFullRange] {
            let step = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ? 2 : 1
            // Ліва половина темна й синя, права — світла й червона.
            let image = try buffer(CGSize(width: 640, height: 416), format) { plane, x, _ in
                let left = x < (plane == 1 ? 320 / step : 320)
                return plane == 0 ? (left ? 40 : 200, 0) : (left ? 200 : 90, left ? 90 : 200)
            }
            CVBufferSetAttachment(image, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            let sample = try XCTUnwrap(try scale(engine, image, CGSize(width: 856, height: 556)))
            XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(sample).value, 7)
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            XCTAssertEqual(attachments?.first?[kCMSampleAttachmentKey_DisplayImmediately] as? Bool, true)
            let result = try XCTUnwrap(CMSampleBufferGetImageBuffer(sample))
            XCTAssertEqual(CVPixelBufferGetPixelFormatType(result), format)
            XCTAssertEqual([CVPixelBufferGetWidth(result), CVPixelBufferGetHeight(result)], [856, 556])
            XCTAssertEqual(CVBufferCopyAttachment(result, kCVImageBufferYCbCrMatrixKey, nil) as? String, kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
            for (x, luma, cb) in [(0, 40, 200), (200, 40, 200), (700, 200, 90), (855, 200, 90)] {
                for y in [0, 300, 555] {
                    XCTAssertEqual(value(result, 0, x, y), luma, accuracy: 1)
                    XCTAssertEqual(value(result, 1, x / step, y / step), cb, accuracy: 1)
                }
            }
        }
        let deep = try buffer(CGSize(width: 64, height: 64), kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) { _, _, _ in (0, 0) }
        XCTAssertNil(try scale(engine, deep, CGSize(width: 100, height: 100)), "10 біт — кадр як є")
    }

    /// Лінійний перехід лишається на місці: ні зсуву картинки, ні зсуву кольору відносно неї.
    func testNoShift() throws {
        let image = try buffer(CGSize(width: 800, height: 400), kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) { plane, x, _ in
            // CbCr пікселя k стоїть на лівому пікселі пари: 2k.
            plane == 0 ? (UInt8(20 + x / 4), 0) : (UInt8(20 + x / 2), 128)
        }
        let result = try XCTUnwrap(CMSampleBufferGetImageBuffer(try XCTUnwrap(try scale(try engine(), image, CGSize(width: 1200, height: 600)))))
        for x in stride(from: 40, to: 1160, by: 80) {
            let expected = 20 + ((Double(x) + 0.5) / 1.5 - 0.5) / 4
            XCTAssertEqual(Double(value(result, 0, x, 300)), expected, accuracy: 1.2)
            XCTAssertEqual(Double(value(result, 1, x / 2, 150)), expected, accuracy: 1.2)
        }
    }

    /// Тонкі лінії лишаються різкішими, ніж після білінійного розтягування.
    func testSharperThanBilinear() throws {
        let image = try buffer(CGSize(width: 640, height: 64), kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) { plane, x, _ in plane == 0 ? (x % 4 < 2 ? 60 : 190, 0) : (128, 128) }
        let result = try XCTUnwrap(CMSampleBufferGetImageBuffer(try XCTUnwrap(try scale(try engine(), image, CGSize(width: 856, height: 86)))))
        func contrast(_ row: [Double]) -> Double { zip(row, row.dropFirst()).map { ($0 - $1) * ($0 - $1) }.reduce(0, +) }
        let sharp = (20..<836).map { Double(value(result, 0, $0, 40)) }
        let linear = (20..<836).map { x -> Double in
            let at = (Double(x) + 0.5) * 640 / 856 - 0.5, k = Int(at), f = at - Double(k)
            return Double(value(image, 0, k, 30)) * (1 - f) + Double(value(image, 0, k + 1, 30)) * f
        }
        XCTAssertGreaterThan(contrast(sharp), contrast(linear) * 1.2)
    }

    // MARK: Кадри справжнього декодера

    private static func code(_ text: String) -> OSType { text.utf8.reduce(0) { $0 << 8 | OSType($1) } }

    /// Кодер → наш `VideoDecoder` (без жодних побажань до формату, як у сеансі) → кадр.
    private func decoded(_ codec: VideoDecoder.Codec, _ format: OSType) throws -> CMSampleBuffer {
        // Дрібна картинка з різкими краями й кольором; зсув площин чи переплутані Cb і Cr її зіпсували б.
        let image = try buffer(CGSize(width: 640, height: 416), format) { plane, x, y in
            plane == 0 ? ((x / 3 + y / 5) % 2 == 0 ? 60 : 190, 0) : ((x / 40) % 2 == 0 ? 90 : 170, (y / 40) % 2 == 0 ? 110 : 150)
        }
        let deep = format == Self.code("444v") || format == Self.code("444f")
        let units = try TestEncoder.encode(codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264, [image], profile: deep ? "HEVC_Main444_AutoLevel" : nil)
        let shown = Shown(), decoder = VideoDecoder(codec: codec, onFrame: { shown.add($0) }, onDecoded: { _ in })
        XCTAssertEqual(decoder.submit(sets: units[0].sets, picture: units[0].picture, time: CMTime(value: 7, timescale: 60)), .ok)
        decoder.finish()
        decoder.close()
        return try XCTUnwrap(shown.frames.first)
    }

    /// Апаратний декодер віддає стиснені `&8v0`, `&8f0`, `&8v4`, `&8f4` (у віртуальному Mac можуть бути й звичайні). Збільшуються всі, вихід
    /// нестиснений, а картинка — та сама, що з розпакованої копії того самого кадру, байт у байт.
    func testFramesOfTheRealDecoder() throws {
        let engine = try engine(), size = CGSize(width: 856, height: 556)
        for (codec, plain, packed) in [(VideoDecoder.Codec.hevc, "420v", "&8v0"), (.h264, "420v", "&8v0"), (.hevc, "420f", "&8f0"), (.h264, "420f", "&8f0"),
                                       (.hevc, "444v", "&8v4"), (.hevc, "444f", "&8f4")] {
            let sample: CMSampleBuffer
            do { sample = try decoded(codec, Self.code(plain)) } catch is XCTSkip { continue }  // кодер цього Mac не вміє 4:4:4
            let image = try XCTUnwrap(CMSampleBufferGetImageBuffer(sample)), format = CVPixelBufferGetPixelFormatType(image), name = "\(codec) \(VideoDecoder.describe(format))"
            XCTAssertTrue([Self.code(plain), Self.code(packed)].contains(format), name)
            #if arch(arm64)
            if !Self.isVirtual { XCTAssertEqual(format, Self.code(packed), "справжній Mac: саме стиснений кадр, інакше тест нічого не доводить") }
            #endif

            // Уся дорога сеансу, а не лише рушій: показано має бути збільшений кадр.
            let shown = Shown(), scaler = SharpScaler(show: { shown.add($0) }, engine: { engine })
            scaler.setTarget(size)
            for _ in 0..<400 where !shown.lock.withLock({ shown.frames.contains { CMSampleBufferGetImageBuffer($0).map(CVPixelBufferGetWidth) == 856 } }) {
                scaler.frame(sample)
                usleep(10_000)
            }
            let result = try XCTUnwrap(shown.lock.withLock { shown.frames.last }.flatMap(CMSampleBufferGetImageBuffer))
            XCTAssertEqual([CVPixelBufferGetWidth(result), CVPixelBufferGetHeight(result)], [856, 556], name)
            XCTAssertEqual(CVPixelBufferGetPixelFormatType(result), Self.code(plain), name)

            let copy = try buffer(CGSize(width: 640, height: 416), Self.code(plain)) { _, _, _ in (0, 0) }
            if format == Self.code(plain) {
                // Віртуальний Mac: кадр уже звичайний. VTPixelTransfer там перераховує колір 4:2:0, тож копіюємо самі байти.
                try copyBytes(image, copy)
            } else {
                var transfer: VTPixelTransferSession?
                VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
                XCTAssertEqual(VTPixelTransferSessionTransferImage(try XCTUnwrap(transfer), from: image, to: copy), noErr)
            }
            CVBufferPropagateAttachments(image, copy)
            let reference = try XCTUnwrap(try scale(engine, copy, size).flatMap(CMSampleBufferGetImageBuffer))
            let off = difference(try bytes(result), try bytes(reference))
            XCTAssertEqual(off.most, 0, "\(name): \(off)")
            XCTAssertGreaterThan(Set(try bytes(result)[0]).count, 20, "справді картинка")
        }
    }

    private static let isVirtual: Bool = {
        var value: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &value, &size, nil, 0) == 0 && value != 0
    }()

    /// Найбільша різниця байтів і скільки їх різних.
    private func difference(_ a: [Data], _ b: [Data]) -> (most: Int, count: Int) {
        guard a.map(\.count) == b.map(\.count) else { return (255, -1) }
        return zip(a, b).reduce(into: (most: 0, count: 0)) { all, pair in
            for (x, y) in zip(pair.0, pair.1) where x != y {
                all.most = max(all.most, abs(Int(x) - Int(y)))
                all.count += 1
            }
        }
    }

    private func copyBytes(_ from: CVPixelBuffer, _ to: CVPixelBuffer) throws {
        let planes = try bytes(from)
        CVPixelBufferLockBaseAddress(to, [])
        defer { CVPixelBufferUnlockBaseAddress(to, []) }
        for (plane, data) in planes.enumerated() {
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(to, plane)), row = CVPixelBufferGetBytesPerRowOfPlane(to, plane)
            let width = CVPixelBufferGetWidthOfPlane(to, plane) * (plane + 1)
            for y in 0..<CVPixelBufferGetHeightOfPlane(to, plane) {
                data.copyBytes(to: (base + y * row).assumingMemoryBound(to: UInt8.self), from: y * width..<(y + 1) * width)
            }
        }
    }

    /// Площини без відступів у кінці рядків.
    private func bytes(_ image: CVPixelBuffer) throws -> [Data] {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        return try (0..<2).map { plane in
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(image, plane)), row = CVPixelBufferGetBytesPerRowOfPlane(image, plane)
            let width = CVPixelBufferGetWidthOfPlane(image, plane) * (plane + 1)
            return (0..<CVPixelBufferGetHeightOfPlane(image, plane)).reduce(into: Data()) { $0.append(Data(bytes: base + $1 * row, count: width)) }
        }
    }
}
