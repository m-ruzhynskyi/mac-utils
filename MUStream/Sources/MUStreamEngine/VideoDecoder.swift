import CoreMedia
import CoreVideo
import Foundation
import MUStreamCore
import VideoToolbox

/// H.264/HEVC → кадри для `AVSampleBufferDisplayLayer`. Декодує апаратно й асинхронно; кадр показується одразу.
public final class VideoDecoder: @unchecked Sendable {
    public enum Codec: Sendable { case h264, hevc }
    public enum Submit: Equatable, Sendable { case ok, needKeyFrame }

    private let codec: Codec
    private let onFrame: @Sendable (CMSampleBuffer) -> Void
    /// Декодування завершено: секунди або nil, якщо кадр зіпсовано.
    private let onDecoded: @Sendable (Double?) -> Void
    private let lock = NSLock()
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var parameterSets: [Data] = []
    private var broken = false

    public init(codec: Codec, onFrame: @escaping @Sendable (CMSampleBuffer) -> Void, onDecoded: @escaping @Sendable (Double?) -> Void) {
        self.codec = codec
        self.onFrame = onFrame
        self.onDecoded = onDecoded
    }

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    /// `sets` — VPS/SPS/PPS ключового кадру без кодів початку (інакше порожньо); `picture` — решта в Annex B.
    public func submit(sets: [Data], picture: Data, time: CMTime) -> Submit {
        let session: VTDecompressionSession, format: CMVideoFormatDescription
        do {
            lock.lock()
            defer { lock.unlock() }
            if !sets.isEmpty, sets != parameterSets || broken || self.session == nil {
                guard open(sets) else { return .needKeyFrame }
            } else if broken {
                return .needKeyFrame
            }
            guard let s = self.session, let f = self.format else { return .needKeyFrame }
            (session, format) = (s, f)
        }
        guard let sample = Self.sample(AnnexB.lengthPrefixed(picture), format: format, time: time) else { return .needKeyFrame }
        let started = CFAbsoluteTimeGetCurrent()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil) {
            [weak self] status, _, image, pts, _ in
            guard let self else { return }
            guard status == noErr, let image, let out = Self.display(image, time: pts) else {
                StreamLog.shared.write("кадр не розкодовано: \(status)")
                lock.withLock { self.broken = true }
                onDecoded(nil)
                return
            }
            onDecoded(CFAbsoluteTimeGetCurrent() - started)
            onFrame(out)
        }
        if status != noErr {
            StreamLog.shared.write("декодер відмовив: \(status)")
            lock.withLock { broken = true }
            return .needKeyFrame
        }
        return .ok
    }

    /// Дочекатися кадрів, що ще декодуються.
    public func finish() {
        let session = lock.withLock { self.session }
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) }
    }

    private func open(_ sets: [Data]) -> Bool {
        if let session { VTDecompressionSessionInvalidate(session) }
        (session, format, parameterSets) = (nil, nil, [])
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
        (self.session, self.format, parameterSets, broken) = (session, format, sets, false)
        let size = CMVideoFormatDescriptionGetDimensions(format)
        StreamLog.shared.write("декодер: \(codec) \(size.width)×\(size.height)")
        return true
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
