import CoreMedia
import VideoToolbox
import XCTest

/// Кодує кадри самим Mac і віддає їх так, як їх шле ПК (Annex B).
enum TestEncoder {
    struct Unit { var sets: [Data]; var picture: Data }

    /// `profile` — для 4:4:4; без нього кодер вибирає сам.
    static func encode(_ type: CMVideoCodecType, _ images: [CVPixelBuffer], profile: String? = nil) throws -> [Unit] {
        var session: VTCompressionSession?
        let first = try XCTUnwrap(images.first)
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(CVPixelBufferGetWidth(first)), height: Int32(CVPixelBufferGetHeight(first)), codecType: type,
                                         encoderSpecification: nil, imageBufferAttributes: nil,
                                         compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session) == noErr, let session
        else { throw XCTSkip("кодер недоступний") }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        if let profile, VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: profile as CFString) != noErr {
            throw XCTSkip("кодер не вміє \(profile)")
        }
        var units: [Unit] = []
        for (n, image) in images.enumerated() {
            VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: CMTime(value: Int64(n), timescale: 60), duration: .invalid,
                                            frameProperties: nil, infoFlagsOut: nil) { _, _, sample in
                if let sample { units.append(unit(sample, hevc: type == kCMVideoCodecType_HEVC)) }
            }
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        }
        VTCompressionSessionInvalidate(session)
        XCTAssertEqual(units.count, images.count)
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
}
