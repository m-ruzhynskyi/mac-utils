import AppKit
import CoreImage
import MUCore
import MURemoteConnections
import ScreenCaptureKit

/// Кадр сильно отличается от прошлого распознанного? Сравниваются уменьшенные до 64×36 серые копии.
struct FrameChange {
    private var last: [UInt8] = []

    mutating func isNoticeable(_ image: CGImage) -> Bool {
        let small = Self.shrink(image)
        let changed = last.isEmpty ? small.count : zip(small, last).reduce(0) { $0 + (abs(Int($1.0) - Int($1.1)) > 12 ? 1 : 0) }
        guard changed * 100 >= small.count else { return false }
        last = small
        return true
    }

    static func shrink(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: 64 * 36)
        pixels.withUnsafeMutableBytes { buffer in
            guard let c = CGContext(data: buffer.baseAddress, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 64,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            c.interpolationQuality = .medium
            c.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 36))
        }
        return pixels
    }
}

/// Где в окне сеанса сам удалённый экран: он бывает меньше окна, вокруг — ровные тёмные поля.
enum RemotePicture {
    static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// Удалённый экран без полей; nil — полей нет. Отдельно он читается заметно лучше, чем мелко внутри большого окна.
    static func cut(_ image: CGImage) -> CGImage? {
        let a = area(image), w = CGFloat(image.width), h = CGFloat(image.height)
        guard a != whole else { return nil }
        return image.cropping(to: CGRect(x: a.minX * w, y: a.minY * h, width: a.width * w, height: a.height * h).integral)
    }

    /// Доли картинки, начало — левый верхний угол. Полей нет или они не определились — вся картинка.
    static func area(_ image: CGImage) -> CGRect {
        let w = 320, h = max(1, min(640, 320 * image.height / max(image.width, 1)))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let c = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            c.interpolationQuality = .medium
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return whole }
        func pixel(_ x: Int, _ y: Int) -> [Int] { (0..<3).map { Int(pixels[(y * w + x) * 4 + $0]) } }
        // Цвет поля — у края окна: слева или, если поля только сверху и снизу, внизу.
        guard let back = [pixel(2, h / 2), pixel(w / 2, h - 3 > 0 ? h - 3 : 0)].first(where: { $0.max()! <= 64 && $0.max()! - $0.min()! <= 12 })
        else { return whole }
        func isBack(_ x: Int, _ y: Int) -> Bool { zip(pixel(x, y), back).allSatisfy { abs($0 - $1) <= 8 } }
        func mostly(_ cells: [(Int, Int)]) -> Bool { cells.reduce(0) { $0 + (isBack($1.0, $1.1) ? 1 : 0) } * 100 >= cells.count * 98 }

        // Столбцы — по средним строкам: панель программы сверху им не мешает.
        let middle = Array(h * 3 / 10 ..< max(h * 7 / 10, h * 3 / 10 + 1))
        func isSide(_ x: Int) -> Bool { mostly(middle.map { (x, $0) }) }
        guard let left = (0..<w).first(where: { !isSide($0) }), let right = (0..<w).last(where: { !isSide($0) }), right > left else { return whole }
        // Строки — по краям картинки: кнопки программы на поле сверху стоят посередине.
        let edge = max(1, (right - left) / 8)
        let ends = Array(left..<left + edge) + Array(right - edge + 1 ... right)
        func isGap(_ y: Int) -> Bool { mostly(ends.map { ($0, y) }) }
        let top = (0..<h / 2).last(where: isGap).map { $0 + 1 } ?? 0
        let bottom = (h / 2..<h).first(where: isGap) ?? h
        let area = CGRect(x: CGFloat(left) / CGFloat(w), y: CGFloat(top) / CGFloat(h),
                          width: CGFloat(right + 1 - left) / CGFloat(w), height: CGFloat(bottom - top) / CGFloat(h))
        return area.width > 0.25 && area.height > 0.25 ? area : whole
    }
}

/// Одно окно сеанса, не чаще кадра в секунду. Неподвижный экран кадров не даёт.
@MainActor
final class SessionStreamCamera: NSObject, SessionCamera {
    var closely = false
    private var stream: SCStream?
    private var output: FrameOutput?
    private var filter: SCContentFilter?
    private var configuration: SCStreamConfiguration?
    private var change = FrameChange()
    private var turn = 0

    func start(_ window: AXNode, onFrame: @escaping @MainActor (CGImage) -> Void) async -> Bool {
        stop()
        let turn = turn
        guard let element = (window as? SystemAXNode)?.element, let id = AXWindowID.of(element),
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              turn == self.turn, let found = content.windows.first(where: { $0.windowID == id }),
              found.owningApplication?.processID == window.processID else { return false }
        let filter = SCContentFilter(desktopIndependentWindow: found)
        let configuration = Self.configuration(filter)
        let output = FrameOutput { [weak self] image in
            guard let self, turn == self.turn, self.change.isNoticeable(image) || self.closely else { return }
            onFrame(image)
        }
        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            try await stream.startCapture()
        } catch {
            return false
        }
        guard turn == self.turn else {
            try? await stream.stopCapture()
            return true // окно уже сменилось: это не отказ захвата
        }
        (self.stream, self.output, self.filter, self.configuration) = (stream, output, filter, configuration)
        return true
    }

    func stop() {
        turn += 1
        change = FrameChange()
        let old = stream
        (stream, output, filter, configuration) = (nil, nil, nil, nil)
        if let old { Task { try? await old.stopCapture() } }
    }

    func snapshot() async -> CGImage? {
        guard let filter, let configuration else { return nil }
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    private static func configuration(_ filter: SCContentFilter) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        let size = filter.contentRect.size, scale = CGFloat(filter.pointPixelScale)
        let shrink = min(1, 2560 / max(size.width * scale, 1))
        c.width = max(1, Int(size.width * scale * shrink))
        c.height = max(1, Int(size.height * scale * shrink))
        c.showsCursor = false
        c.capturesAudio = false
        c.ignoreShadowsSingleWindow = true
        c.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        c.queueDepth = 3
        return c
    }
}

private final class FrameOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "mu.remote.offer", qos: .utility)
    private let context = CIContext()
    private let onImage: @MainActor (CGImage) -> Void

    init(_ onImage: @escaping @MainActor (CGImage) -> Void) { self.onImage = onImage }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let picture = CIImage(cvImageBuffer: buffer)
        guard let image = context.createCGImage(picture, from: picture.extent) else { return }
        let onImage = onImage
        Task { @MainActor in onImage(image) }
    }
}
