import CoreMedia
import CoreVideo
import Foundation
import MUStreamCore
import VideoToolbox
import os

/// H.264/HEVC → кадри для `AVSampleBufferDisplayLayer`. Декодує апаратно й асинхронно; кадр показується одразу.
public final class VideoDecoder: @unchecked Sendable {
    public enum Codec: Sendable { case h264, hevc }
    public enum Submit: Equatable, Sendable { case ok, needKeyFrame }

    private let codec: Codec
    private let onFrame: @Sendable (CMSampleBuffer) -> Void
    /// Декодування завершено: секунди або nil, якщо кадр зіпсовано.
    private let onDecoded: @Sendable (Double?) -> Void
    /// Стереже три поля нижче. Під ним не можна викликати VideoToolbox: той чекає на колбеки кадрів.
    private let lock = NSLock()
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var parameterSets: [Data] = []
    /// Окремо від `lock`: ставить колбек кадру, зокрема поки стара сесія закривається.
    private let broken = OSAllocatedUnfairLock(initialState: false)
    /// Формат пікселів пишемо в журнал раз на сесію декодера: видно, чи справді вийшов 4:4:4 і повний діапазон.
    private let pixelsLogged = OSAllocatedUnfairLock(initialState: false)

    public init(codec: Codec, onFrame: @escaping @Sendable (CMSampleBuffer) -> Void, onDecoded: @escaping @Sendable (Double?) -> Void) {
        self.codec = codec
        self.onFrame = onFrame
        self.onDecoded = onDecoded
    }

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    /// Викликати з одного потоку. `sets` — VPS/SPS/PPS ключового кадру без кодів початку (інакше порожньо); `picture` — решта в Annex B.
    public func submit(sets: [Data], picture: Data, time: CMTime) -> Submit {
        let isBroken = broken.withLock { $0 }
        if !sets.isEmpty, isBroken || lock.withLock({ session == nil || parameterSets != sets }) {
            guard open(sets) else { return .needKeyFrame }
        } else if isBroken {
            return .needKeyFrame
        }
        guard case let (session?, format?) = lock.withLock({ (session, format) }) else { return .needKeyFrame }
        guard let sample = Self.sample(AnnexB.lengthPrefixed(picture), format: format, time: time) else { return .needKeyFrame }
        let started = CFAbsoluteTimeGetCurrent()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil) {
            [weak self] status, _, image, pts, _ in
            guard let self else { return }
            guard status == noErr, let image, let out = Self.display(image, time: pts) else {
                StreamLog.shared.write("кадр не розкодовано: \(status)")
                broken.withLock { $0 = true }
                onDecoded(nil)
                return
            }
            onDecoded(CFAbsoluteTimeGetCurrent() - started)
            // Без `$0` у `defer`: компілятор CI (Swift 6.4) не бачить там аргументу замикання.
            let first = pixelsLogged.withLock { (logged: inout Bool) -> Bool in
                let was = logged
                logged = true
                return !was
            }
            if first {
                StreamLog.shared.write("кадри: \(Self.describe(CVPixelBufferGetPixelFormatType(image))) \(CVPixelBufferGetWidth(image))×\(CVPixelBufferGetHeight(image))")
            }
            onFrame(out)
        }
        if status != noErr {
            StreamLog.shared.write("декодер відмовив: \(status)")
            broken.withLock { $0 = true }
            return .needKeyFrame
        }
        return .ok
    }

    /// Чи є відкрита сесія.
    var isOpen: Bool { lock.withLock { session != nil } }

    /// Дочекатися кадрів, що ще декодуються.
    public func finish() {
        let session = lock.withLock { self.session }
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) }
    }

    /// Закрити сесію, дочекавшись її кадрів. Не викликати під замком, який беруть `onFrame` чи `onDecoded`.
    public func close() {
        let old = lock.withLock {
            defer { (session, format, parameterSets) = (nil, nil, []) }
            return session
        }
        guard let old else { return }
        VTDecompressionSessionWaitForAsynchronousFrames(old)
        VTDecompressionSessionInvalidate(old)
    }

    private func open(_ sets: [Data]) -> Bool {
        close()
        guard let format = Self.format(codec, sets) else { return false }
        let image: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any], kCVPixelBufferMetalCompatibilityKey: true]
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                                  imageBufferAttributes: image as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
        guard status == noErr, let session else {
            StreamLog.shared.write("декодер не створено: \(status)")
            return false
        }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        // Кадрів старої сесії вже немає, тож їхні помилки нової не зіпсують.
        broken.withLock { $0 = false }
        pixelsLogged.withLock { $0 = false }
        lock.withLock { (self.session, self.format, parameterSets) = (session, format, sets) }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        StreamLog.shared.write("декодер: \(codec) \(size.width)×\(size.height)")
        return true
    }

    /// FourCC і що він означає для чіткості: `420v`/`420f` — 4:2:0, `444v`/`444f` — 4:4:4; `f` — повний діапазон.
    static func describe(_ type: OSType) -> String {
        let code = String((0..<4).map { Character(UnicodeScalar(UInt8((type >> (24 - $0 * 8)) & 0xFF))) })
        let chroma = code.hasPrefix("444") || code.hasPrefix("x444") ? "4:4:4" : code.hasPrefix("422") || code.hasPrefix("x422") ? "4:2:2" : code.hasPrefix("420") || code.hasPrefix("x420") ? "4:2:0" : "?"
        let range = code.hasSuffix("f") ? "повний діапазон" : code.hasSuffix("v") ? "обмежений діапазон" : ""
        return "\(code) (\([chroma, range].filter { !$0.isEmpty && $0 != "?" }.joined(separator: ", ")))"
    }

    private static func format(_ codec: Codec, _ sets: [Data]) -> CMVideoFormatDescription? {
        let storage = sets.map { $0 as NSData }
        let pointers = storage.map { $0.bytes.assumingMemoryBound(to: UInt8.self) }, sizes = sets.map(\.count)
        var format: CMFormatDescription?
        let status = withExtendedLifetime(storage) {
            switch codec {
            case .h264:
                CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers,
                                                                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            case .hevc:
                CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers,
                                                                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
            }
        }
        if status != noErr { StreamLog.shared.write("опис відео не створено: \(status)") }
        return format
    }

    private static func sample(_ data: Data, format: CMVideoFormatDescription, time: CMTime) -> CMSampleBuffer? {
        guard !data.isEmpty else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block,
              data.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) }) == noErr
        else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid), size = data.count
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
                                  sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        return sample
    }

    private static func display(_ image: CVImageBuffer, time: CMTime) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &format) == noErr, let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample else { return nil }
        if let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            list.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }
}
