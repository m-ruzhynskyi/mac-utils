import CMoonlight
import CoreMedia
import Foundation
import MUStreamCore

/// Те, що сеанс знає про з’єднання; у тестах — підставне.
protocol StreamLink: Sendable {
    func start(host: HostAddress, info: ServerInfo, rtsp: String?, settings: StreamSettings, key: Data, iv: Data,
               onFrame: @escaping @Sendable (CMSampleBuffer) -> Void, onEvent: @escaping @Sendable (StreamConnection.Event) -> Void)
    func stop(_ done: (@Sendable () -> Void)?)
    func waitUntilStopped(seconds: Double)
    func snapshot() -> StreamStats?
}

/// Обгортка над moonlight-common-c. Бібліотека глобальна: з’єднання завжди одне, тож і екземпляр один.
public final class StreamConnection: StreamLink, @unchecked Sendable {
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
    /// Просили 4:4:4, а ПК дав 4:2:0: позначка на панелі сеансу.
    private var wants444 = false, missing444 = false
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
                (self.onEvent, self.onFrame, self.sound, sawFrame, lastStage, running) = (onEvent, onFrame, settings.sound, false, "", true)
                meter = StatsMeter(now: Self.now)
                (wants444, missing444) = (settings.yuv444 && settings.codec != .h264, false)
                return false
            }
            guard !cancelled else { return }
            var config = STREAM_CONFIGURATION()
            LiInitializeStreamConfiguration(&config)
            config.width = Int32(settings.width)
            config.height = Int32(settings.height)
            config.fps = Int32(settings.fps)
            config.bitrate = Int32(settings.bitrate(host444: info.codecModes & SCM_HEVC_REXT8_444 != 0))
            config.streamingRemotely = host.isTailscale ? STREAM_CFG_REMOTE : STREAM_CFG_AUTO
            config.packetSize = host.isTailscale ? 1024 : 1392
            config.audioConfiguration = Self.stereo
            config.supportedVideoFormats = Self.formats(settings, server: info.codecModes)
            StreamLog.shared.write("ПК: кодеки 0x\(String(info.codecModes, radix: 16)) (\(Self.describe(codecModes: info.codecModes))), просимо 0x\(String(config.supportedVideoFormats, radix: 16)), "
                + "\(config.bitrate) кбіт/с, обмежений діапазон")
            config.colorSpace = COLORSPACE_REC_709
            // Обмежений діапазон (16–235), як просить Moonlight-qt для AVSampleBufferDisplayLayer (vt_avsamplelayer.mm):
            // цей шар — і в MU Stream. Повний просять лише рендерери, що самі перетворюють кольори шейдером (Metal, libplacebo).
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

    /// Зупиняє з’єднання (можна під час встановлення). Ввід, надісланий раніше, бібліотека ще доставляє: `stopInputStream` спорожняє
    /// чергу, а ENet чекає підтвердження до 2 с. Надіслане після виклику губиться. `done` — коли бібліотека повністю зупинилася.
    public func stop(_ done: (@Sendable () -> Void)? = nil) {
        lock.withLock {
            (onEvent, onFrame) = (nil, nil)
            stops += 1
        }
        LiInterruptConnection()
        queue.async { [self] in
            if lock.withLock({ running }) {
                LiStopConnection()
                closeDecoder()
                lock.withLock { (audio, running) = (nil, false) }
            }
            done?()
        }
    }

    /// Чекає, поки `stop` завершиться, але не довше. Головний потік зупинці не потрібен.
    public func waitUntilStopped(seconds: Double) {
        let stopped = DispatchSemaphore(value: 0)
        queue.async { stopped.signal() }
        _ = stopped.wait(timeout: .now() + seconds)
    }

    /// Декодер чекає на свої кадри, а їхні колбеки беруть `lock`, тож закривати його можна лише поза замком.
    private func closeDecoder() {
        let old = lock.withLock {
            defer { decoder = nil }
            return decoder
        }
        old?.close()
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

    /// Що з кодеків оголосив ПК (`ServerCodecModeSupport`), коротко для журналу.
    static func describe(codecModes m: Int32) -> String {
        let named: [(Int32, String)] = [(SCM_H264, "H.264"), (SCM_HEVC, "HEVC"), (SCM_HEVC_MAIN10, "HEVC 10 біт"), (SCM_HEVC_REXT8_444, "HEVC 4:4:4"),
                                        (SCM_AV1_MAIN8, "AV1"), (SCM_H264_HIGH8_444, "H.264 4:4:4")]
        let found = named.filter { m & $0.0 != 0 }.map(\.1)
        return found.isEmpty ? "нічого відомого" : found.joined(separator: ", ")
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
        return lock.withLock {
            var stats = meter.snapshot(now: Self.now, rttMs: known ? Int(rtt) : nil, bytes: video.byteCountReceived)
            stats.no444 = missing444
            return stats
        }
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
        let got444 = format & VIDEO_FORMAT_MASK_YUV444 != 0
        StreamLog.shared.write("відео: \(codec)\(got444 ? " 4:4:4" : "") (формат 0x\(String(format, radix: 16)))")
        let missing = lock.withLock { missing444 = wants444 && !got444; return missing444 }
        if missing { StreamLog.shared.write("ПК не дав 4:4:4: кольоровий текст буде м’якшим (кодер ПК не вміє HEVC 4:4:4 або його вимкнено в Sunshine)") }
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
        closeDecoder()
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
        let (sets, picture, time) = Self.unpack(du)
        return decoder.submit(sets: sets, picture: picture, time: time) == .ok ? DR_OK : DR_NEED_IDR
    }

    /// Довжини й час походять із пакетів ПК: жодне значення не повинне зупиняти програму.
    static func unpack(_ du: DECODE_UNIT) -> (sets: [Data], picture: Data, time: CMTime) {
        var sets: [Data] = [], picture = Data(capacity: min(max(Int(du.fullLength), 0), 16 << 20)), entry = du.bufferList
        while let item = entry?.pointee {
            entry = item.next
            guard let data = item.data, item.length > 0 else { continue }
            let bytes = UnsafeRawBufferPointer(start: data, count: Int(item.length))
            if item.bufferType == BUFFER_TYPE_PICDATA { picture.append(contentsOf: bytes) } else { sets += AnnexB.split(Data(bytes)) }
        }
        return (sets, picture, CMTime(value: CMTimeValue(clamping: du.presentationTimeUs), timescale: 1_000_000))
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
        video.cleanup = { hub.closeDecoder() }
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
