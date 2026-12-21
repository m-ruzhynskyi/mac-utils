import AVFoundation
import CStreamGlue
import Foundation
import MUStreamCore
import os

/// Opus від ПК → навушники. Затримка тримається малою: див. `AudioQueue`.
public final class AudioPlayer: @unchecked Sendable {
    private let decoder: OpaquePointer
    private let channels: Int, maxFrames = 5760
    private let queue: OSAllocatedUnfairLock<AudioQueue>
    private var pcm: [Float]
    private let control = DispatchQueue(label: "mustream.audio")
    private var engine: AVAudioEngine?
    private var observer: (any NSObjectProtocol)?
    private let rate: Double

    public init?(rate: Int, channels: Int, streams: Int, coupled: Int, mapping: [UInt8]) {
        guard channels == 2, mapping.count >= channels,
              let decoder = mus_opus_create(Int32(rate), Int32(channels), Int32(streams), Int32(coupled), mapping) else { return nil }
        self.decoder = decoder
        self.channels = channels
        self.rate = Double(rate)
        // Запас 20 мс перед початком; понад 120 мс — скидаємо до 40 мс.
        queue = .init(initialState: AudioQueue(channels: channels, prebuffer: rate / 50, target: rate / 25, limit: rate * 3 / 25))
        pcm = [Float](repeating: 0, count: maxFrames * channels)
    }

    deinit { mus_opus_destroy(decoder) }

    /// Викликається з одного потоку бібліотеки. nil — пакет загубився, Opus замаскує пропуск.
    public func play(_ packet: UnsafeBufferPointer<UInt8>?, lostFrames: Int) {
        let frames = pcm.withUnsafeMutableBufferPointer {
            mus_opus_decode(decoder, packet?.baseAddress, Int32(packet?.count ?? 0), $0.baseAddress!, Int32(packet == nil ? min(lostFrames, maxFrames) : maxFrames))
        }
        guard frames > 0 else { return }
        pcm.withUnsafeBufferPointer { samples in
            let part = UnsafeBufferPointer(rebasing: samples[..<(Int(frames) * channels)])
            queue.withLockUnchecked { $0.push(part) }
        }
    }

    public var bufferedFrames: Int { queue.withLock { $0.frames } }

    public func start() {
        control.async { [self] in
            guard engine == nil else { return }
            let engine = AVAudioEngine(), queue = queue, channels = channels
            guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels)) else { return }
            var scratch = [Float](repeating: 0, count: 16384 * channels)
            let node = AVAudioSourceNode(format: format) { _, _, count, list in
                let n = min(Int(count), 16384)
                scratch.withUnsafeMutableBufferPointer { all in
                    let part = UnsafeMutableBufferPointer(rebasing: all[..<(n * channels)])
                    queue.withLockUnchecked { $0.pull(into: part) }
                    for (c, buffer) in UnsafeMutableAudioBufferListPointer(list).enumerated() {
                        guard let out = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                        for i in 0..<n { out[i] = part[i * channels + c] }
                        for i in n..<max(n, Int(count)) { out[i] = 0 }
                    }
                }
                return noErr
            }
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            self.engine = engine
            run(engine)
            // Під’єднали навушники або змінили вихід: система зупиняє engine, запускаємо знову.
            observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
                self?.control.async { if let engine = self?.engine { self?.run(engine) } }
            }
        }
    }

    private func run(_ engine: AVAudioEngine) {
        do { try engine.start() } catch { StreamLog.shared.write("звук не запущено: \(error.localizedDescription)") }
    }

    public func stop() {
        control.sync {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            engine?.stop()
            (engine, observer) = (nil, nil)
        }
    }
}
