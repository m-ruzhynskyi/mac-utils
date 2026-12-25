import CoreMedia
import Foundation
import IOSurface
import ScreenCaptureKit

/// Живая картинка одного окна (ScreenCaptureKit): общая для «Поверх всех» (⌃⌥P) и мини-окон Dock.
/// Кадры никуда не пишет: отдаёт последний на главном потоке.
package final class WindowStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Кадр и то, что посчитал `inspect` (на очереди захвата).
    package typealias Frame = @MainActor (IOSurface, [UInt8]) -> Void

    private let queue = DispatchQueue(label: "macutils.window-stream")
    private let inspect: (@Sendable (IOSurface) -> [UInt8])?
    private let onFrame: Frame
    private let onStop: @MainActor (Bool) -> Void
    /// Создаётся один раз в `init`, дальше только читается.
    private var stream: SCStream!

    /// Окно по номеру среди всех Space. Без «Записи экрана» macOS покажет запрос — проверять до вызова.
    package static func window(_ id: CGWindowID) async throws -> SCWindow? {
        try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false).windows.first { $0.windowID == id }
    }

    /// `onStop` — захват остановили не мы: окно закрыли, разрешение забрали. true — человек сам, кнопкой macOS в строке меню.
    package init(window: SCWindow, configuration: SCStreamConfiguration, inspect: (@Sendable (IOSurface) -> [UInt8])? = nil,
                 onFrame: @escaping Frame, onStop: @escaping @MainActor (Bool) -> Void) throws {
        self.inspect = inspect
        self.onFrame = onFrame
        self.onStop = onStop
        super.init()
        stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    }

    package func start() async throws { try await stream.startCapture() }
    package func stop() async { try? await stream.stopCapture() }
    package func update(_ configuration: SCStreamConfiguration) async { try? await stream.updateConfiguration(configuration) }

    package func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return }
        let box = SurfaceBox(surface: surface), note = inspect?(surface) ?? []
        DispatchQueue.main.async { [onFrame] in MainActor.assumeIsolated { onFrame(box.surface, note) } }
    }

    package func stream(_ stream: SCStream, didStopWithError error: Error) {
        let isByUser = (error as? SCStreamError)?.code == .userStopped
        DispatchQueue.main.async { [onStop] in MainActor.assumeIsolated { onStop(isByUser) } }
    }
}

private struct SurfaceBox: @unchecked Sendable { let surface: IOSurface }
