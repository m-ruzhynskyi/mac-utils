import AVFoundation
import CoreAudio
import Foundation
import os

/// Микс между главным потоком (пишет) и звуковым (читает).
package final class WinterSoundBridge: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: WinterSoundMix())
    package init() {}
    package var mix: WinterSoundMix {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }
}

/// Куда идёт звук. На Mac — `WinterEngineOutput`; в тестах — `SilentAudioOutput`, который только запоминает вызовы.
@MainActor
package protocol WinterAudioOutput: AnyObject {
    var isRunning: Bool { get }
    @discardableResult func start(bridge: WinterSoundBridge) -> Bool
    func stop()
}

package enum WinterAudioGuard {
    /// Под тестами звук не воспроизводится никогда, даже если тест забыл подменить вывод.
    package static let underTests: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil || env["XCTestSessionIdentifier"] != nil
            || NSClassFromString("XCTestCase") != nil
    }()
}

/// Вывод через AVAudioEngine: один источник, моно. Только вывод — микрофон и разрешения не нужны.
@MainActor
package final class WinterEngineOutput: WinterAudioOutput {
    private var engine: AVAudioEngine?
    package init() {}
    package var isRunning: Bool { engine?.isRunning ?? false }

    @discardableResult package func start(bridge: WinterSoundBridge) -> Bool {
        guard !WinterAudioGuard.underTests else { return false }
        if let engine, engine.isRunning { return true }
        let e = AVAudioEngine()
        let rate = e.outputNode.outputFormat(forBus: 0).sampleRate
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate > 0 ? rate : 48000, channels: 1) else { return false }
        let synth = WinterSynth(sampleRate: format.sampleRate)
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, list -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            guard let first = buffers.first?.mData else { return noErr }
            let out = first.assumingMemoryBound(to: Float.self)
            synth.render(out, frames: Int(frameCount), target: bridge.mix)
            for b in buffers.dropFirst() { b.mData?.copyMemory(from: first, byteCount: Int(b.mDataByteSize)) }
            return noErr
        }
        e.attach(node)
        e.connect(node, to: e.mainMixerNode, format: format)
        do { try e.start() } catch { return false }
        engine = e
        return true
    }

    package func stop() {
        engine?.stop()
        engine = nil
    }
}

/// Для тестов: ничего не играет, считает запуски.
@MainActor
package final class SilentAudioOutput: WinterAudioOutput {
    package private(set) var starts = 0
    package private(set) var stops = 0
    package private(set) var isRunning = false
    package init() {}
    @discardableResult package func start(bridge: WinterSoundBridge) -> Bool {
        if !isRunning { starts += 1 }
        isRunning = true
        return true
    }
    package func stop() {
        if isRunning { stops += 1 }
        isRunning = false
    }
}

/// «На созвоне»: микрофоном по умолчанию сейчас кто-то пользуется. Читается только флаг устройства — без доступа к звуку
/// и без запроса разрешений.
package enum WinterCallDetector {
    package static var inCall: Bool {
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return false }
        var running = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        addr.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }
}
