import CMoonlight
import CoreMedia
import Foundation
import MUStreamCore

/// Обгортка над moonlight-common-c. Бібліотека глобальна: з’єднання завжди одне, тож і екземпляр один.
public final class StreamConnection: @unchecked Sendable {
    public enum Event: Sendable {
        case stage(String)
        case connected
        case firstFrame
        case ended(EndReason)
    }

    public static let shared = StreamConnection()
    /// Стерео: маска 3, два канали.
    public static let surroundInfo = 0x3 << 16 | 2
    private static let stereo: Int32 = (0x3 << 16) | (2 << 8) | 0xCA

    /// `LiStartConnection`/`LiStopConnection` блокують і не можуть іти одночасно.
    private let queue = DispatchQueue(label: "mustream.connection", qos: .userInitiated)
    private let lock = NSLock()
    private var onEvent: (@Sendable (Event) -> Void)?
    private var onFrame: (@Sendable (CMSampleBuffer) -> Void)?
    private var decoder: VideoDecoder?
    private var audio: AudioPlayer?
    private var audioFrames = 240
    private var sound = true
    private var sawFrame = false
    private var meter = StatsMeter(now: 0)
    private var lastStage = ""
    private var running = false
    /// Росте з кожним `stop`: з’єднання, скасоване ще в черзі, не починається (`LiStartConnection` скидає прапорець переривання).
    private var stops = 0

    private init() {}

    private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    // MARK: Початок і кінець

    public func start(host: HostAddress, info: ServerInfo, rtsp: String?, settings: StreamSettings, key: Data, iv: Data,
                      onFrame: @escaping @Sendable (CMSampleBuffer) -> Void, onEvent: @escaping @Sendable (Event) -> Void) {
        let ticket = lock.withLock { stops }
        queue.async { [self] in
            let cancelled = lock.withLock {
                guard ticket == stops else { return true }
                (self.onEvent, self.onFrame, sound, sawFrame, lastStage, running) = (onEvent, onFrame, settings.sound, false, "", true)
                meter = StatsMeter(now: Self.now)
                return false
            }
            guard !cancelled else { return }
            var config = STREAM_CONFIGURATION()
            LiInitializeStreamConfiguration(&config)
            config.width = Int32(settings.width)
            config.height = Int32(settings.height)
            config.fps = Int32(settings.fps)
            config.bitrate = Int32(settings.bitrateKbps)
            config.streamingRemotely = host.isTailscale ? STREAM_CFG_REMOTE : STREAM_CFG_AUTO
            config.packetSize = host.isTailscale ? 1024 : 1392
            config.audioConfiguration = Self.stereo
            config.supportedVideoFormats = Self.formats(settings, server: info.codecModes)
            config.colorSpace = COLORSPACE_REC_709
            config.colorRange = COLOR_RANGE_LIMITED
            config.encryptionFlags = Int32(bitPattern: 0xFFFF_FFFF)
            withUnsafeMutableBytes(of: &config.remoteInputAesKey) { $0.copyBytes(from: key.prefix(16)) }
            withUnsafeMutableBytes(of: &config.remoteInputAesIv) { $0.copyBytes(from: iv.prefix(16)) }

            var (listener, video, sound) = Self.callbacks()
            let status = host.host.withCString { address in
                info.appVersion.withCString { version in
                    info.gfeVersion.withCString { gfe in
                        (rtsp ?? "").withCString { url in
                            var server = SERVER_INFORMATION()
                            LiInitializeServerInformation(&server)
                            server.address = address
                            server.serverInfoAppVersion = version
                            server.serverInfoGfeVersion = info.gfeVersion.isEmpty ? nil : gfe
                            server.rtspSessionUrl = rtsp == nil ? nil : url
                            server.serverCodecModeSupport = info.codecModes
                            return LiStartConnection(&server, &config, &listener, &video, &sound, nil, 0, nil, 0)
                        }
                    }
                }
            }
            if status != 0 {
                let stage = lock.withLock { lastStage }
                emit(.ended(.failed(.stageFailed(stage.isEmpty ? "початок" : stage, Int(status)))))
            }
        }
    }

    /// Зупиняє з’єднання (можна під час встановлення). `done` — коли бібліотека повністю зупинилася.
    public func stop(_ done: (@Sendable () -> Void)? = nil) {
        lock.withLock {
            (onEvent, onFrame) = (nil, nil)
            stops += 1
        }
        LiInterruptConnection()
        queue.async { [self] in
            if lock.withLock({ running }) {
                LiStopConnection()
                lock.withLock { (decoder, audio, running) = (nil, nil, false) }
            }
            done?()
        }
    }

    static func formats(_ settings: StreamSettings, server: Int32) -> Int32 {
        var out: Int32 = 0
        if settings.codec != .h264 {
            out |= VIDEO_FORMAT_H265
            if settings.yuv444, server & SCM_HEVC_REXT8_444 != 0 { out |= VIDEO_FORMAT_H265_REXT8_444 }
        }
        if settings.codec != .hevc { out |= VIDEO_FORMAT_H264 }
        return out
    }

    /// Чи вміє ПК вибраний кодек.
    public static func supports(_ codec: StreamSettings.Codec, server: Int32) -> Bool {
        codec != .hevc || server & SCM_HEVC != 0
    }

    // MARK: Статистика

    /// Знімок за час від попереднього. nil — немає з’єднання.
    public func snapshot() -> StreamStats? {
        guard lock.withLock({ running && onEvent != nil && sawFrame }) else { return nil }
        var rtt: UInt32 = 0, variance: UInt32 = 0, video = RTP_VIDEO_STATS()
        let known = LiGetEstimatedRttInfo(&rtt, &variance)
        LiGetRTPVideoStats(&video)
        return lock.withLock { meter.snapshot(now: Self.now, rttMs: known ? Int(rtt) : nil, bytes: video.byteCountReceived) }
    }

    // MARK: Події бібліотеки

    private func emit(_ event: Event) { lock.withLock { onEvent }?(event) }

    private func stage(_ number: Int32) -> String {
        let name = LiGetStageName(number).map { String(cString: $0) } ?? "\(number)"
        lock.withLock { lastStage = name }
        return name
    }

    private func videoSetup(_ format: Int32) -> Int32 {
        let codec: VideoDecoder.Codec
        if format & VIDEO_FORMAT_MASK_H265 != 0 { codec = .hevc } else if format & VIDEO_FORMAT_MASK_H264 != 0 { codec = .h264 } else { return -1 }
        StreamLog.shared.write("відео: \(codec)\(format & VIDEO_FORMAT_MASK_YUV444 != 0 ? " 4:4:4" : "")")
        let decoder = VideoDecoder(codec: codec) { [weak self] sample in
            guard let self else { return }
            let (show, first) = lock.withLock { () -> ((@Sendable (CMSampleBuffer) -> Void)?, Bool) in
                let first = !self.sawFrame
                self.sawFrame = true
                return (self.onFrame, first)
            }
            show?(sample)
            if first { emit(.firstFrame) }
        } onDecoded: { [weak self] seconds in
            guard let self else { return }
            lock.withLock { if let seconds { self.meter.decoded(seconds: seconds) } else { self.meter.dropped() } }
        }
        lock.withLock { self.decoder = decoder }
        return 0
    }

    private func submit(_ unit: UnsafeMutablePointer<DECODE_UNIT>) -> Int32 {
        let du = unit.pointee
        let decoder = lock.withLock { () -> VideoDecoder? in
            meter.received(frame: du.frameNumber)
            return self.decoder
        }
        guard let decoder else { return DR_OK }
        var sets: [Data] = [], picture = Data(capacity: Int(du.fullLength)), entry = du.bufferList
        while let item = entry?.pointee {
            let bytes = UnsafeRawBufferPointer(start: item.data, count: Int(item.length))
            if item.bufferType == BUFFER_TYPE_PICDATA { picture.append(contentsOf: bytes) } else { sets += AnnexB.split(Data(bytes)) }
            entry = item.next
        }
        let time = CMTime(value: CMTimeValue(du.presentationTimeUs), timescale: 1_000_000)
        return decoder.submit(sets: sets, picture: picture, time: time) == .ok ? DR_OK : DR_NEED_IDR
    }

    private func audioInit(_ config: OPUS_MULTISTREAM_CONFIGURATION) -> Int32 {
        guard lock.withLock({ sound }) else { return 0 }
        let mapping = withUnsafeBytes(of: config.mapping) { Array($0) }
        guard let player = AudioPlayer(rate: Int(config.sampleRate), channels: Int(config.channelCount), streams: Int(config.streams),
                                       coupled: Int(config.coupledStreams), mapping: mapping) else {
            StreamLog.shared.write("звук: формат не підтримано")
            return 0  // без звуку, але з картинкою
        }
        lock.withLock { (audio, audioFrames) = (player, Int(config.samplesPerFrame)) }
        return 0
    }

    private func audioPlay(_ data: UnsafeMutablePointer<CChar>?, _ length: Int32) {
        let (player, frames) = lock.withLock { (audio, audioFrames) }
        guard let player else { return }
        guard let data, length > 0 else { return player.play(nil, lostFrames: frames) }
        data.withMemoryRebound(to: UInt8.self, capacity: Int(length)) {
            player.play(UnsafeBufferPointer(start: $0, count: Int(length)), lostFrames: frames)
        }
    }

    private static func callbacks() -> (CONNECTION_LISTENER_CALLBACKS, DECODER_RENDERER_CALLBACKS, AUDIO_RENDERER_CALLBACKS) {
        var listener = CONNECTION_LISTENER_CALLBACKS()
        LiInitializeConnectionCallbacks(&listener)
        listener.stageStarting = { n in
            let name = hub.stage(n)
            StreamLog.shared.write("етап: \(name)")
            hub.emit(.stage(name))
        }
        listener.stageFailed = { n, code in hub.emit(.ended(.failed(.stageFailed(hub.stage(n), Int(code))))) }
        listener.connectionStarted = { hub.emit(.connected) }
        listener.connectionTerminated = { code in hub.emit(.ended(StreamFailure.termination(Int(code)))) }
        listener.connectionStatusUpdate = { status in StreamLog.shared.write(status == CONN_STATUS_OKAY ? "зв’язок знову добрий" : "слабкий зв’язок") }

        var video = DECODER_RENDERER_CALLBACKS()
        LiInitializeVideoCallbacks(&video)
        video.setup = { format, _, _, _, _, _ in hub.videoSetup(format) }
        video.cleanup = { hub.lock.withLock { hub.decoder = nil } }
        video.submitDecodeUnit = { unit in unit.map { hub.submit($0) } ?? DR_OK }

        var sound = AUDIO_RENDERER_CALLBACKS()
        LiInitializeAudioCallbacks(&sound)
        sound.`init` = { _, config, _, _ in config.map { hub.audioInit($0.pointee) } ?? -1 }
        sound.start = { hub.lock.withLock { hub.audio }?.start() }
        sound.stop = { hub.lock.withLock { hub.audio }?.stop() }
        sound.cleanup = { hub.lock.withLock { hub.audio = nil } }
        sound.decodeAndPlaySample = { data, length in hub.audioPlay(data, length) }
        sound.capabilities = CAPABILITY_SUPPORTS_ARBITRARY_AUDIO_DURATION
        return (listener, video, sound)
    }
}

/// Замикання для C не можуть захоплювати навіть `Self`.
private var hub: StreamConnection { StreamConnection.shared }
