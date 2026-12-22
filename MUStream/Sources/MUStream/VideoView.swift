import AppKit
import AVFoundation
import MUStreamCore
import MUStreamEngine

/// Картинка з ПК і миша над нею.
final class VideoView: NSView {
    let video = AVSampleBufferDisplayLayer()
    /// Рамка показаної частини: обрізає кадр потоку до області (етап 0), без обрізки — збігається з ним.
    let clip = CALayer()
    private(set) var mapper = PointerMapper(view: .zero, stream: .zero)
    var streamSize = CGSize(width: 1920, height: 1080) { didSet { needsLayout = true } }
    /// Область потоку (пікселі ПК), яку показати замість усього стола; nil — увесь стіл.
    var crop: CGRect? { didSet { if crop != oldValue { needsLayout = true } } }
    /// Що видно у вікні: область чи весь потік — від цього пропорції вікна й «реальний розмір».
    var shownSize: CGSize { mapper(for: bounds.size, scale: 0).source.size }

    /// Миша йде на ПК, лише поки сеанс живий.
    var isLive = false {
        didSet {
            window?.invalidateCursorRects(for: self)
            if isLive != oldValue { lastPress = nil }  // новий сеанс — без старої точки
        }
    }
    /// Курсор Mac захоплено, йдуть лише зсуви.
    var isCaptured = false { didSet { if isCaptured != oldValue { delta = MouseDelta() } } }
    /// Курсор щойно переставили: перший зсув від macOS містить цей стрибок, і камера смикнулася б.
    var skipsNextMove = false
    /// Скільки рухів миші дійшло до вікна.
    private(set) var moves = 0
    /// Ділянка панелі: над нею миша керує панеллю, а не ПК.
    var panelFrame: NSRect? { didSet { if panelFrame != oldValue { window?.invalidateCursorRects(for: self) } } }

    /// Рядок заголовка, показаний поверх картинки (вікно лише з областю): над ним миша належить Mac.
    var titlebarHeight: CGFloat = 0 { didSet { if titlebarHeight != oldValue { window?.invalidateCursorRects(for: self) } } }
    /// Вільна миша без натиснутих кнопок: точка у в’ю й чи щойно зайшла; nil — вийшла з вікна.
    var onHover: ((_ at: NSPoint?, _ entered: Bool) -> Void)?

    var onMove: ((PointerMapper.Position) -> Void)?
    var onMoveBy: ((Int16, Int16) -> Void)?
    /// Рух над картинкою з вільним курсором; true — курсор знову захоплено.
    var onReturn: (() -> Bool)?
    /// Натиснули кнопку над картинкою; true — клацання лише захопило курсор.
    var onCapturingClick: (() -> Bool)?
    var onButton: ((InputSender.Button, Bool, NSEvent) -> Void)?
    var onScroll: ((Int16, Int16, NSEvent) -> Void)?
    var onTopEdge: ((Bool) -> Void)?

    private var scroll = ScrollAccumulator(), delta = MouseDelta()
    private var pressed: Set<InputSender.Button> = []
    /// Де ПК побачив останнє натискання кнопки (вільний курсор).
    /// Останнє натискання, що пішло на ПК: кнопка, точка ПК, точка у вікні й час події.
    private var lastPress: (button: InputSender.Button, position: PointerMapper.Position, at: NSPoint, time: TimeInterval)?
    private static let hiddenCursor = NSCursor(image: NSImage(size: NSSize(width: 16, height: 16)), hotSpot: .zero)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        video.videoGravity = .resize  // прямокутник рахуємо самі, щоб миша й картинка збігалися
        video.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        clip.actions = ["bounds": NSNull(), "position": NSNull()]
        clip.masksToBounds = true
        clip.addSublayer(video)
        layer?.addSublayer(clip)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self))
        registerForDraggedTypes([.fileURL])
    }

    // MARK: Файли з Finder: лише шляхи й точка, вирішує вікно

    /// Файли й теки верхнього рівня, як їх тягнуть.
    var onDragFiles: ((_ phase: ControlEvent.DragPhase, _ files: [URL], _ at: NSPoint) -> NSDragOperation)?
    var onDropFiles: ((_ files: [URL], _ at: NSPoint) -> Bool)?

    private func files(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    private func at(_ info: NSDraggingInfo) -> NSPoint { convert(info.draggingLocation, from: nil) }

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { onDragFiles?(.enter, files(info), at(info)) ?? [] }
    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation { onDragFiles?(.move, files(info), at(info)) ?? [] }
    override func draggingExited(_ info: NSDraggingInfo?) { _ = onDragFiles?(.exit, [], .zero) }
    /// Так: «приймаю» від Mac Utils може прийти, коли миша вже стоїть — оновлення без руху віддає AppKit `.copy`, і кидок
    /// не повертається у Finder. Подій `move` від цього не більшає (ліміт і поріг у вікні).
    override func wantsPeriodicDraggingUpdates() -> Bool { true }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool { onDropFiles?(files(info), at(info)) ?? false }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? 0
        mapper = mapper(for: bounds.size, scale: scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Прямокутники — у перевернутих координатах вікна; шар без перевороту рахує від низу.
        let flipped = layer?.isGeometryFlipped ?? true
        clip.frame = Self.layerRect(mapper.video, height: bounds.height, flipped: flipped)
        let inside = mapper.streamFrame.offsetBy(dx: -mapper.video.minX, dy: -mapper.video.minY)
        video.frame = Self.layerRect(inside, height: mapper.video.height, flipped: flipped)
        if scale > 0 { video.contentsScale = scale }
        CATransaction.commit()
        window?.invalidateCursorRects(for: self)
        if scale > 0, mapper.video.width > 0 {
            surface = CGSize(width: (mapper.video.width * scale).rounded(), height: (mapper.video.height * scale).rounded())
        }
    }

    private func mapper(for size: CGSize, scale: CGFloat) -> PointerMapper {
        PointerMapper(view: size, stream: streamSize, pixelsPerPoint: scale, crop: crop)
    }

    static func layerRect(_ rect: CGRect, height: CGFloat, flipped: Bool) -> CGRect {
        flipped ? rect : CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    /// Пікселі екрана під картинкою. Не рівні потоку — картинка масштабується (панель це показує, журнал пише).
    private(set) var surface: CGSize? {
        didSet { if let surface, surface != oldValue { onSurface?(surface) } }
    }
    var onSurface: ((CGSize) -> Void)?

    /// Курсор ПК уже є на картинці; свій над нею ховаємо, крім панелі.
    override func resetCursorRects() {
        guard isLive else { return }
        if titlebarHeight > 0 { addCursorRect(NSRect(x: 0, y: 0, width: bounds.width, height: titlebarHeight), cursor: .arrow) }
        let below = NSRect(x: 0, y: titlebarHeight, width: bounds.width, height: max(0, bounds.height - titlebarHeight))
        let area = mapper.video.intersection(below)
        guard !area.isEmpty else { return }
        guard let panel = panelFrame?.intersection(area), !panel.isEmpty else { return addCursorRect(area, cursor: Self.hiddenCursor) }
        for part in [NSRect(x: area.minX, y: area.minY, width: area.width, height: panel.minY - area.minY),
                     NSRect(x: area.minX, y: panel.maxY, width: area.width, height: area.maxY - panel.maxY),
                     NSRect(x: area.minX, y: panel.minY, width: panel.minX - area.minX, height: panel.height),
                     NSRect(x: panel.maxX, y: panel.minY, width: area.maxX - panel.maxX, height: panel.height)] where part.width > 0 && part.height > 0 {
            addCursorRect(part, cursor: Self.hiddenCursor)
        }
        addCursorRect(panel, cursor: .arrow)
    }

    // MARK: Миша

    private func point(_ event: NSEvent) -> NSPoint { convert(event.locationInWindow, from: nil) }

    private func move(_ event: NSEvent) {
        moves += 1
        if !isCaptured, onReturn?() == true { return }
        if isCaptured {
            if skipsNextMove { skipsNextMove = false; return }
            let step = delta.add(dx: event.deltaX, dy: event.deltaY)
            if step.x != 0 || step.y != 0 { onMoveBy?(step.x, step.y) }
            return
        }
        let p = point(event)
        if pressed.isEmpty { onHover?(p, false) }
        // Від верху екрана до панелі включно: на екрані з вирізом вона нижче, і дорогою до неї не має зникнути.
        onTopEdge?(p.y < 6 || panelFrame.map { p.y < $0.maxY + 12 && p.x > $0.minX - 12 && p.x < $0.maxX + 12 } ?? false)
        guard isLive, !pressed.isEmpty || !(panelFrame?.contains(p) ?? false) && p.y >= titlebarHeight, let position = mapper.position(p) else { return }
        onMove?(position)
    }

    private func button(_ button: InputSender.Button, _ down: Bool, _ event: NSEvent) {
        guard isLive else { return }
        // Відпускання — лише для натиснутої тут кнопки: клацання, що активувало вікно, на ПК не йде.
        if down {
            // Відфільтроване натискання (чорна смуга, захоплення курсора) — теж клацання для macOS: стара точка вже не «перша».
            guard isCaptured || mapper.contains(point(event)) else { lastPress = nil; return }
            if onCapturingClick?() == true { lastPress = nil; return }
            pressed.insert(button)
        } else if pressed.remove(button) == nil { return }
        // Подвійне клацання вирішує macOS (`clickCount`), а Windows — сама, за місцем: друге натискання далі ніж на ±2
        // пікселі від першого для неї вже окреме. Точка Mac — це 1,5–2 пікселі ПК, і тремтіння руки його ламає;
        // тому друге натискання — туди ж, де було перше.
        // Лише свіже (в межах інтервалу подвійного клацання) й поруч (до ~4 пікселів ПК): `clickCount` рахує macOS, і
        // попереднє клацання могло піти повз нас (активувало вікно, панель) — тоді стара точка дала б перетягування на ПК.
        if down, !isCaptured, event.clickCount > 1, let last = lastPress, last.button == button,
           event.timestamp - last.time <= NSEvent.doubleClickInterval, pcPixels(from: last.at, to: point(event)) <= 4 {
            onMove?(last.position)
        } else {
            move(event)
            if down {
                let p = point(event)
                lastPress = isCaptured ? nil : mapper.position(p).map { (button, $0, p, event.timestamp) }
            }
        }
        onButton?(button, down, event)
    }

    /// Відстань між точками вікна в пікселях ПК.
    private func pcPixels(from a: NSPoint, to b: NSPoint) -> CGFloat {
        guard mapper.video.width > 0, mapper.video.height > 0 else { return .infinity }
        let shown = mapper.source.size
        return max(abs(a.x - b.x) * shown.width / mapper.video.width, abs(a.y - b.y) * shown.height / mapper.video.height)
    }

    /// Відпустити кнопки миші (втрата фокуса).
    func releaseButtons(_ send: (InputSender.Button) -> Void) {
        pressed.forEach(send)
        pressed = []
        lastPress = nil
    }

    override func mouseMoved(with event: NSEvent) { move(event) }
    override func mouseEntered(with event: NSEvent) { if !isCaptured, pressed.isEmpty { onHover?(point(event), true) } }
    override func mouseExited(with _: NSEvent) { if pressed.isEmpty { onHover?(nil, false) } }
    override func mouseDragged(with event: NSEvent) { move(event) }
    override func rightMouseDragged(with event: NSEvent) { move(event) }
    override func otherMouseDragged(with event: NSEvent) { move(event) }
    override func mouseDown(with event: NSEvent) { button(.left, true, event) }
    override func mouseUp(with event: NSEvent) { button(.left, false, event) }
    override func rightMouseDown(with event: NSEvent) { button(.right, true, event) }
    override func rightMouseUp(with event: NSEvent) { button(.right, false, event) }
    override func otherMouseDown(with event: NSEvent) { Self.other(event).map { button($0, true, event) } }
    override func otherMouseUp(with event: NSEvent) { Self.other(event).map { button($0, false, event) } }

    private static func other(_ event: NSEvent) -> InputSender.Button? {
        switch event.buttonNumber {
        case 2: .middle
        case 3: .back
        case 4: .forward
        default: nil
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard isLive, isCaptured || mapper.contains(point(event)) else { return }
        let step = scroll.add(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)
        if step.x != 0 || step.y != 0 { onScroll?(step.x, step.y, event) }
    }
}
