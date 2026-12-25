import CMoonlight
import Foundation
import Metal
import MUStreamCore
import VideoToolbox

/// `--self-test`: чи все потрібне є в зібраній програмі. Без вікон, мережі й звуку; даних користувача не торкається.
public enum SelfTest {
    public struct Check: Sendable {
        public let name: String
        public let ok: Bool
    }

    public static func run() -> [Check] {
        [
            Check(name: "moonlight-common-c", ok: LiGetStageName(Int32(STAGE_RTSP_HANDSHAKE)).map { !String(cString: $0).isEmpty } ?? false),
            Check(name: "OpenSSL: ключ і сертифікат", ok: ClientIdentity.generate() != nil),
            Check(name: "файл зв’язування: запис і читання", ok: store()),
            Check(name: "Opus: декодер звуку", ok: AudioPlayer(rate: 48000, channels: 2, streams: 1, coupled: 1, mapping: [0, 1]) != nil),
            Check(name: "HEVC: апаратний декодер", ok: VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)),
            Check(name: "чітке масштабування: Metal", ok: CubicEngine() != nil || MTLCreateSystemDefaultDevice() == nil),
            Check(name: "H.264: апаратний декодер", ok: VTIsHardwareDecodeSupported(kCMVideoCodecType_H264)),
        ]
    }

    private static func store() -> Bool {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mu-stream-self-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        guard let address = HostAddress("127.0.0.1") else { return false }
        do {
            try HostStore(folder: folder).remember(address, certificate: "test", name: "test")
            return try HostStore(folder: folder).host(address)?.certificate == "test"
        } catch { return false }
    }
}
