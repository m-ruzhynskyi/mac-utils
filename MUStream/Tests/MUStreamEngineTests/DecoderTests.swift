import CoreMedia
import MUStreamCore
import VideoToolbox
import XCTest
@testable import MUStreamEngine

/// Справжні H.264 і HEVC: кадри кодує сам Mac, декодер отримує їх у тому вигляді, в якому їх шле ПК (Annex B).
final class DecoderTests: XCTestCase {
    private struct Unit { var sets: [Data]; var picture: Data }

    private func encode(_ type: CMVideoCodecType, frames: Int, width: Int32 = 640, height: Int32 = 360) throws -> [Unit] {
        var session: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: nil, width: width, height: height, codecType: type, encoderSpecification: nil, imageBufferAttributes: nil,
                                         compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session) == noErr, let session
        else { throw XCTSkip("кодер недоступний") }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        var units: [Unit] = []
        for n in 0..<frames {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, Int(width), Int(height), kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &buffer)
            let image = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(image, [])
            memset(CVPixelBufferGetBaseAddress(image), Int32(40 + n * 10), CVPixelBufferGetDataSize(image))
            CVPixelBufferUnlockBaseAddress(image, [])
            VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: CMTime(value: Int64(n), timescale: 60), duration: .invalid,
                                            frameProperties: nil, infoFlagsOut: nil) { _, _, sample in
                if let sample { units.append(Self.unit(sample, hevc: type == kCMVideoCodecType_HEVC)) }
            }
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        }
        VTCompressionSessionInvalidate(session)
        XCTAssertEqual(units.count, frames)
        return units
    }

    private static func unit(_ sample: CMSampleBuffer, hevc: Bool) -> Unit {
        var sets: [Data] = []
        let format = CMSampleBufferGetFormatDescription(sample)!
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        if attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true {
            var count = 0, i = 0
            repeat {
                var pointer: UnsafePointer<UInt8>?, size = 0
                if hevc {
                    CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
                } else {
                    CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
                }
                if let pointer { sets.append(Data(bytes: pointer, count: size)) }
                i += 1
            } while i < count
        }
        let block = CMSampleBufferGetDataBuffer(sample)!
        var raw = Data(count: CMBlockBufferGetDataLength(block)), picture = Data(), at = 0
        raw.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
        while at + 4 <= raw.count {
            let size = raw[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
            picture += [0, 0, 0, 1] + raw[(at + 4)..<(at + 4 + size)]
            at += 4 + size
        }
        return Unit(sets: sets, picture: picture)
    }

    private final class Sink: @unchecked Sendable {
        let lock = NSLock()
        var frames: [CMSampleBuffer] = [], bad = 0
        func decoder(_ codec: VideoDecoder.Codec) -> VideoDecoder {
            VideoDecoder(codec: codec) { frame in self.lock.withLock { self.frames.append(frame) } } onDecoded: { time in if time == nil { self.lock.withLock { self.bad += 1 } } }
        }
    }

    private func check(_ codec: VideoDecoder.Codec, _ type: CMVideoCodecType) throws {
        let units = try encode(type, frames: 8), sink = Sink(), decoder = sink.decoder(codec)
        for (n, unit) in units.enumerated() {
            XCTAssertEqual(decoder.submit(sets: unit.sets, picture: unit.picture, time: CMTime(value: Int64(n), timescale: 60)), .ok)
        }
        decoder.finish()
        XCTAssertEqual(sink.frames.count, 8)
        XCTAssertEqual(sink.bad, 0)
        XCTAssertEqual(sink.frames.map { CMSampleBufferGetPresentationTimeStamp($0).value }, Array(0..<8), "порядок збережено")
        let frame = try XCTUnwrap(sink.frames.first), image = try XCTUnwrap(CMSampleBufferGetImageBuffer(frame))
        XCTAssertEqual(CVPixelBufferGetWidth(image), 640)
        let attachments = CMSampleBufferGetSampleAttachmentsArray(frame, createIfNecessary: false) as? [[CFString: Any]]
        XCTAssertEqual(attachments?.first?[kCMSampleAttachmentKey_DisplayImmediately] as? Bool, true)
    }

    func testHEVC() throws { try check(.hevc, kCMVideoCodecType_HEVC) }
    func testH264() throws { try check(.h264, kCMVideoCodecType_H264) }

    func testNeedsKeyFrameFirstAndRecovers() throws {
        let units = try encode(kCMVideoCodecType_HEVC, frames: 3), sink = Sink(), decoder = sink.decoder(.hevc)
        XCTAssertEqual(decoder.submit(sets: [], picture: units[1].picture, time: .zero), .needKeyFrame)
        XCTAssertEqual(decoder.submit(sets: [Data([1, 2, 3])], picture: units[0].picture, time: .zero), .needKeyFrame, "зіпсовані параметри")
        XCTAssertEqual(decoder.submit(sets: units[0].sets, picture: units[0].picture, time: .zero), .ok)
        decoder.finish()
        XCTAssertEqual(sink.frames.count, 1)
    }

    /// ПК змінив роздільність посеред сеансу.
    func testResolutionChange() throws {
        let small = try encode(kCMVideoCodecType_HEVC, frames: 2), large = try encode(kCMVideoCodecType_HEVC, frames: 1, width: 1280, height: 720)
        let sink = Sink(), decoder = sink.decoder(.hevc)
        for unit in small + large { XCTAssertEqual(decoder.submit(sets: unit.sets, picture: unit.picture, time: .zero), .ok); decoder.finish() }
        XCTAssertEqual(sink.frames.compactMap { CMSampleBufferGetImageBuffer($0).map(CVPixelBufferGetWidth) }, [640, 640, 1280])
    }

    /// Декодер звуку без відтворення: `start()` не викликається, звукова система не чіпається.
    func testOpusSilenceAndLoss() throws {
        let player = try XCTUnwrap(AudioPlayer(rate: 48000, channels: 2, streams: 1, coupled: 1, mapping: [0, 1]))
        // Пакет Opus із тишею: CELT 20 мс, стерео.
        [0xFC, 0xFF, 0xFE].withUnsafeBufferPointer { player.play($0, lostFrames: 240) }
        XCTAssertEqual(player.bufferedFrames, 960)
        player.play(nil, lostFrames: 240)
        XCTAssertEqual(player.bufferedFrames, 1200)
        XCTAssertNil(AudioPlayer(rate: 48000, channels: 6, streams: 4, coupled: 2, mapping: [0, 1, 2, 3, 4, 5]))
    }

    func testSelfTest() {
        for check in SelfTest.run() { XCTAssertTrue(check.ok, check.name) }
    }

    func testInputEvents() {
        var sender = InputSender()
        var e = sender.event(.control, down: true)
        XCTAssertEqual([Int(e.code), Int(e.action), Int(e.modifiers)], [Int(Int16(bitPattern: 0x80A2)), 3, 2])
        e = sender.event(.home, down: true)
        XCTAssertEqual(Int(e.modifiers), 0x12, "Ctrl ще натиснуто, Home — розширена")
        e = sender.event(.control, down: false)
        XCTAssertEqual([Int(e.action), Int(e.modifiers)], [4, 0])
    }

    func testOfferedFormats() {
        var settings = StreamSettings()
        XCTAssertEqual(StreamConnection.formats(settings, server: 0x101), 0x101)
        settings.codec = .hevc
        settings.yuv444 = true
        XCTAssertEqual(StreamConnection.formats(settings, server: 0x101), 0x100, "ПК не вміє 4:4:4")
        XCTAssertEqual(StreamConnection.formats(settings, server: 0x80101), 0x500)
        XCTAssertFalse(StreamConnection.supports(.hevc, server: 0x1))
        XCTAssertTrue(StreamConnection.supports(.auto, server: 0x1))
    }
}
