import CoreMedia
import CoreVideo
import Foundation
import Metal
import MUStreamCore

/// Чітке збільшення кадрів, коли режим екрана Mac не перемикається («Не змінювати масштаб Mac»): бікубічний
/// фільтр на GPU до пікселів екрана під картинкою. Далі кадр показує той самий шар, уже без розтягування.
///
/// Площини Y і CbCr масштабуються окремо, формат, матриця й діапазон — як у потоку: кольори рахує macOS, як і без нас.
///
/// Показ не чекає на GPU: не встигає — кадр іде як є (збільшить шар), а запізнілі збільшені відкидаються. Старіший кадр
/// ніколи не з’являється після новішого.
public final class SharpScaler: @unchecked Sendable {
    /// Скільки кадрів може одночасно бути на GPU; більше — вже затримка.
    static let inFlightLimit = 2
    /// Довше за це (секунди від кадру до готової картинки) — повільно.
    static let slowFrame = 0.008
    /// Стільки повільних кадрів понад швидкі — і до зміни розміру чи нового сеансу кадри йдуть як є.
    static let slowLimit = 60

    private let lock = NSLock()
    private let show: @Sendable (CMSampleBuffer) -> Void
    private let makeEngine: @Sendable () -> (any SharpScaling)?
    // Усе нижче — під `lock`.
    private var engine: (any SharpScaling)?, enginePending = false, engineFailed = false
    private var target: CGSize?
    private var last = 0, shown = 0, inFlight = 0, slow = 0, gaveUp = false
    private var frames = 0, bypassed = 0, seconds = 0.0

    /// `show` викликається під замком з потоку декодера чи Metal, завжди від старіших кадрів до новіших.
    public convenience init(show: @escaping @Sendable (CMSampleBuffer) -> Void) { self.init(show: show) { CubicEngine() } }

    init(show: @escaping @Sendable (CMSampleBuffer) -> Void, engine: @escaping @Sendable () -> (any SharpScaling)?) {
        self.show = show
        makeEngine = engine
    }

    /// До якого розміру (пікселі екрана) збільшувати; nil — кадри йдуть як є.
    public func setTarget(_ size: CGSize?) {
        let build = lock.withLock { () -> Bool in
            guard size != target else { return false }
            report()
            (target, slow, gaveUp) = (size, 0, false)
            guard size != nil, engine == nil, !enginePending, !engineFailed else { return false }
            enginePending = true
            return true
        }
        guard build else { return }
        // Шейдер збирається десятки мілісекунд: не на головному потоці й не на потоці декодера.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let made = makeEngine()
            lock.withLock { (engine, enginePending, engineFailed) = (made, false, made == nil) }
            if made == nil { StreamLog.shared.write("чітке масштабування недоступне: кадри збільшує macOS") }
        }
    }

    /// Сеанс скінчився чи почався новий: кадри, що ще на GPU, не показувати.
    public func reset() {
        lock.withLock {
            report()
            (shown, slow, gaveUp) = (last, 0, false)
        }
    }

    /// Кадр від декодера.
    public func frame(_ sample: CMSampleBuffer) {
        let started = CFAbsoluteTimeGetCurrent()
        let job = lock.withLock { () -> (engine: any SharpScaling, size: CGSize, number: Int)? in
            last += 1
            guard let target, let engine, !gaveUp else { pass(sample, last); return nil }
            guard inFlight < Self.inFlightLimit else {
                bypassed += 1
                tooSlow()
                pass(sample, last)
                return nil
            }
            inFlight += 1
            return (engine, target, last)
        }
        guard let job else { return }
        nonisolated(unsafe) let original = sample
        job.engine.scale(original, to: job.size) { [self] scaled in
            lock.withLock {
                inFlight -= 1
                let took = CFAbsoluteTimeGetCurrent() - started
                if scaled != nil { (frames, seconds) = (frames + 1, seconds + took) } else { bypassed += 1 }
                if scaled == nil || took > Self.slowFrame { tooSlow() } else { slow = max(0, slow - 1) }
                pass(scaled ?? original, job.number)
            }
        }
    }

    /// Під замком. Новіший уже показано — цей відкинути.
    private func pass(_ sample: CMSampleBuffer, _ number: Int) {
        guard number > shown else { return }
        shown = number
        show(sample)
    }

    private func tooSlow() {
        slow += 1
        guard slow >= Self.slowLimit, !gaveUp else { return }
        gaveUp = true
        StreamLog.shared.write("чітке масштабування не встигає або не вдається: далі кадри збільшує macOS")
    }

    /// Рядок журналу про те, скільки це коштувало.
    private func report() {
        if let target, frames + bypassed > 0 {
            StreamLog.shared.write("чітке масштабування до \(Int(target.width))×\(Int(target.height)): кадрів \(frames), у середньому "
                + String(format: "%.1f", seconds / Double(max(1, frames)) * 1000) + " мс, без нього \(bypassed)")
        }
        (frames, bypassed, seconds) = (0, 0, 0)
    }
}

/// Збільшує один кадр; `done` — рівно один раз, з будь-якого потоку; nil — не вдалося (показати кадр як є).
protocol SharpScaling: Sendable {
    func scale(_ sample: CMSampleBuffer, to size: CGSize, done: @escaping @Sendable (CMSampleBuffer?) -> Void)
}

/// Бікубічне збільшення (B = 0, C = 0,75) одним проходом шейдера Metal: 5 апаратних вибірок замість 16 читань. На тексті —
/// різкість Lanczos на 6 точок утричі дешевше; кути ядра (не більше 1 % ваги) відкинуто. Викликати з одного потоку за раз.
final class CubicEngine: SharpScaling, @unchecked Sendable {
    private let queue: any MTLCommandQueue, state: any MTLComputePipelineState, cache: CVMetalTextureCache
    private let lock = NSLock()
    private var pool: CVPixelBufferPool?, poolKey: [Int] = []

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let function = (try? device.makeLibrary(source: Self.shader, options: nil))?.makeFunction(name: "enlarge"),
              let state = try? device.makeComputePipelineState(function: function) else { return nil }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess, let cache else { return nil }
        (self.queue, self.state, self.cache) = (queue, state, cache)
    }

    func scale(_ sample: CMSampleBuffer, to size: CGSize, done: @escaping @Sendable (CMSampleBuffer?) -> Void) {
        guard let image = CMSampleBufferGetImageBuffer(sample), let work = lock.withLock({ prepare(image, size) }) else { return done(nil) }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        nonisolated(unsafe) let (out, held) = (work.out, (image, work.textures))
        work.commands.addCompletedHandler { commands in
            // Текстури й вхідний кадр живуть, поки GPU не закінчив.
            withExtendedLifetime(held) { done(commands.status == .completed ? VideoDecoder.display(out, time: time) : nil) }
        }
        work.commands.commit()
    }

    /// Вхід → вихід: 8 біт, дві площини; решту (10 біт) показуємо як є. Апаратний декодер віддає кадри, стиснені без втрат
    /// (`&8v0`, `&8f0`, `&8v4`, `&8f4`): читати їх шейдер може, писати — ні, тож вихід нестиснений.
    static let formats: [OSType: OSType] = {
        let v420 = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, f420 = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let v444 = kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange, f444 = kCVPixelFormatType_444YpCbCr8BiPlanarFullRange
        func code(_ text: String) -> OSType { text.utf8.reduce(0) { $0 << 8 | OSType($1) } }
        // Стиснених 4:4:4 у заголовках CoreVideo немає — лише код.
        return [v420: v420, f420: f420, v444: v444, f444: f444, kCVPixelFormatType_Lossless_420YpCbCr8BiPlanarVideoRange: v420,
                kCVPixelFormatType_Lossless_420YpCbCr8BiPlanarFullRange: f420, code("&8v4"): v444, code("&8f4"): f444]
    }()
    private var refused: OSType?

    private func prepare(_ image: CVPixelBuffer, _ size: CGSize) -> (commands: any MTLCommandBuffer, out: CVPixelBuffer, textures: [CVMetalTexture])? {
        let (width, height, format) = (CVPixelBufferGetWidth(image), CVPixelBufferGetHeight(image), CVPixelBufferGetPixelFormatType(image))
        guard let plain = Self.formats[format], CVImageBufferGetCleanRect(image) == CGRect(x: 0, y: 0, width: width, height: height) else {
            if refused != format { StreamLog.shared.write("чітке масштабування не вміє кадрів \(VideoDecoder.describe(format)) \(width)×\(height)") }
            refused = format
            return nil
        }
        guard let out = output(Int(size.width), Int(size.height), plain) else { return nil }
        CVBufferPropagateAttachments(image, out)
        var held: [CVMetalTexture] = [], planes: [(from: any MTLTexture, to: any MTLTexture)] = []
        for plane in 0..<2 {
            guard let from = texture(image, plane, .shaderRead), let to = texture(out, plane, .shaderWrite),
                  let source = CVMetalTextureGetTexture(from), let target = CVMetalTextureGetTexture(to) else { return nil }
            held += [from, to]
            planes.append((source, target))
        }
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder(dispatchType: .concurrent) else { return nil }
        encoder.setComputePipelineState(state)
        for (plane, (from, to)) in planes.enumerated() {
            // 4:2:0 у H.264 і HEVC: CbCr стоїть на лівому пікселі пари, а не посередині — інакше колір з’їхав би відносно яскравості.
            var shift = SIMD2<Float>(0, 0)
            if from.width < width, plane == 1,
               CVBufferCopyAttachment(image, kCVImageBufferChromaLocationTopFieldKey, nil) as? String != kCVImageBufferChromaLocation_Center as String {
                shift.x = 0.25 * (1 - Float(width) / Float(size.width)) / Float(from.width)
            }
            encoder.setTexture(from, index: 0)
            encoder.setTexture(to, index: 1)
            encoder.setBytes(&shift, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
            encoder.dispatchThreads(MTLSize(width: to.width, height: to.height, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: state.threadExecutionWidth, height: state.maxTotalThreadsPerThreadgroup / state.threadExecutionWidth, depth: 1))
        }
        encoder.endEncoding()
        return (commands, out, held)
    }

    /// Кадр із запасу: пам’ять повертається, коли шар його відпустить.
    private func output(_ width: Int, _ height: Int, _ format: OSType) -> CVPixelBuffer? {
        if poolKey != [width, height, Int(format)] {
            let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                                               kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any], kCVPixelBufferMetalCompatibilityKey: true]
            pool = nil
            CVMetalTextureCacheFlush(cache, 0)
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
            poolKey = [width, height, Int(format)]
        }
        guard let pool else { return nil }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        return made
    }

    private func texture(_ image: CVPixelBuffer, _ plane: Int, _ usage: MTLTextureUsage) -> CVMetalTexture? {
        var made: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, image, [kCVMetalTextureUsage: usage.rawValue] as CFDictionary, plane == 0 ? .r8Unorm : .rg8Unorm,
                                                  CVPixelBufferGetWidthOfPlane(image, plane), CVPixelBufferGetHeightOfPlane(image, plane), plane, &made)
        return made
    }

    /// Текстом: `swift build` файлів `.metal` не збирає.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    constexpr sampler smooth(filter::linear, address::clamp_to_edge, coord::normalized);
    kernel void enlarge(texture2d<half> from [[texture(0)]], texture2d<half, access::write> to [[texture(1)]],
                        constant float2 &shift [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
        constexpr float C = 0.75;
        float2 size = float2(from.get_width(), from.get_height());
        float2 p = ((float2(at) + 0.5) / float2(to.get_width(), to.get_height()) + shift) * size - 0.5;
        float2 f = fract(p), base = floor(p) + 0.5;
        // Ваги чотирьох сусідів на вісь; два середні — однією вибіркою між ними.
        float2 w0 = f * (-C + f * (2 * C - C * f));
        float2 w1 = 1 + f * f * ((C - 3) + (2 - C) * f);
        float2 w3 = f * f * (-C + C * f);
        float2 w2 = 1 - w0 - w1 - w3, mid = w1 + w2;
        float2 a = (base - 1) / size, m = (base + w2 / mid) / size, b = (base + 2) / size;
        half4 sum = from.sample(smooth, m) * half(mid.x * mid.y)
            + from.sample(smooth, float2(a.x, m.y)) * half(w0.x * mid.y) + from.sample(smooth, float2(b.x, m.y)) * half(w3.x * mid.y)
            + from.sample(smooth, float2(m.x, a.y)) * half(mid.x * w0.y) + from.sample(smooth, float2(m.x, b.y)) * half(mid.x * w3.y);
        float total = mid.x * mid.y + (w0.x + w3.x) * mid.y + mid.x * (w0.y + w3.y);
        to.write(sum / half(total), at);
    }
    """
}
