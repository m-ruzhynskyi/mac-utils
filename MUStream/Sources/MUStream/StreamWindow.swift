import AppKit
import AVFoundation
import MUStreamCore
import MUStreamEngine

/// Вікно сеансу. Клавіші отримує саме, без перехоплення й без «Універсального доступу».
class StreamWindow: NSWindow, NSWindowDelegate {
    private let content = NSView()
    private let view = VideoView(frame: .zero)
    private let panel = SessionPanel()
    private let overlay = OverlayView()
    private var translator = KeyTranslator()
    private(set) var mouse = MouseCapture()
    /// Де зберігається «захоплювати мишу» (одне налаштування на всі сеанси й обидва вигляди вікна). Тести підміняють.
    var captureStore: UserDefaults = StreamWindow.captureDefaults
    /// Звідки нові вікна беруть `captureStore`; тести ставлять свій набір, щоб не чіпати налаштування програми.
    nonisolated(unsafe) static var captureDefaults: UserDefaults = .standard
    static let captureKey = "captureMouse"
    /// Збережене налаштування; уперше — вимкнено: повний екран сам мишу не захоплює.
    var captureEnabled: Bool { captureStore.object(forKey: Self.captureKey) as? Bool ?? false }
    /// «Перемикати роздільність екрана Mac» на весь екран (типово так), у тому ж наборі налаштувань.
    static let switchDisplayKey = "switchDisplayMode"
    var switchesDisplay: Bool { captureStore.object(forKey: Self.switchDisplayKey) as? Bool ?? true }
    private var cursorGrabbed = false
    private var watch = MouseWatch(moves: 0, received: 0), watchTimer: Timer?, ticks = 0
    /// Останній прочитаний список системних вікон над нашим і номер захоплення, для якого його читали.
    private var overlays: Set<Int> = [], captureNumber = 0, rereadOnReturn = false
    /// `keyState` бачить клавіші: без дозволу «Моніторинг введення» він може завжди казати «відпущена».
    private var keyStateWorks = false
    private var sender: any InputSink
    private(set) var mode = StreamSettings.WindowMode.window {
        didSet {
            // Хоч би як увійшли чи вийшли (⌃⌥⇧F, зелена кнопка, зміна екрана).
            guard mode != oldValue else { return }
            if mode == .window { releaseMouse() } else { captureIfFullScreen() }
            updateDisplayMode()
        }
    }
    /// Від `begin` до закриття, навіть якщо вікно сховане чи сеанс уже скінчився.
    private(set) var isOpen = false
    private var windowedFrame: NSRect?
    private var hideTimer: Timer?
    private var lastStats = ""
    /// «масштаб ×0,82» — пікселі екрана під картинкою не рівні потоку.
    private var scaleNote = ""

    var onDisconnect: (() -> Void)?
    var onRetry: (() -> Void)?
    var onClose: (() -> Void)?

    init(sender: any InputSink = InputSender()) {
        self.sender = sender
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800), styleMask: Self.windowStyle,
                   backing: .buffered, defer: true)
        title = "MU Stream"
        isReleasedWhenClosed = false
        collectionBehavior = [.fullScreenPrimary, .managed]
        contentMinSize = Self.minSize
        backgroundColor = .black
        delegate = self
        content.autoresizesSubviews = true
        contentView = content
        for part in [view, overlay] {
            part.frame = content.bounds
            part.autoresizingMask = [.width, .height]
            content.addSubview(part)
        }
        panel.isHidden = true
        content.addSubview(panel)
        dropHint.isHidden = true
        content.addSubview(dropHint)
        view.onDragFiles = { [weak self] in self?.dragFiles($0, $1, at: $2) ?? [] }
        view.onDropFiles = { [weak self] in self?.dropFiles($0, at: $1) ?? false }
        panel.onCancelFiles = { [weak self] in self?.cancelFilesPressed() }
        view.onMove = { [weak self] in self?.sender.move($0) }
        view.onMoveBy = { [weak self] in self?.sender.move(dx: $0, dy: $1) }
        view.onReturn = { [weak self] in
            // У звичайному вікні рух не захоплює: курсор може просто йти до заголовка чи Dock.
            guard let self, mode != .window, mouse.isSuspended, canCapture else { return false }
            if watch.isCovered(by: overlays) {
                // Можливо, вже закрили: перечитати, не чекаючи таймера.
                if !rereadOnReturn { rereadOnReturn = true; readOverlays() }
                return false
            }
            mouse.release()
            screensChanged()  // поки курсор був у macOS, спосіб показу не мінявся
            captureIfFullScreen()
            return mouse.isCaptured
        }
        view.onCapturingClick = { [weak self] in
            guard let self, mouse.click(fullScreen: mode != .window, canCapture: canCapture) else { return false }
            applyMouse()
            return true
        }
        view.onButton = { [weak self] button, down, event in
            guard let self else { return }
            if down { send(translator.pointer(mods: Self.mods(event))) }
            sender.button(button, down: down)
        }
        view.onScroll = { [weak self] x, y, event in
            guard let self else { return }
            send(translator.pointer(mods: Self.mods(event)))
            sender.scroll(x: x, y: y)
        }
        view.onHover = { [weak self] in self?.hoverTitlebar($0, entered: $1) }
        view.onTopEdge = { [weak self] near in if near { self?.showPanel() } }
        view.onSurface = { [weak self] in self?.surfaceChanged($0) }
        panel.onFullScreen = { [weak self] in self?.toggleMode() }
        panel.onMouse = { [weak self] in self?.toggleMouse() }
        panel.onDisconnect = { [weak self] in self?.onDisconnect?() }
        overlay.onRetry = { [weak self] in self?.onRetry?() }
        overlay.onClose = { [weak self] in self?.close() }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    // Вікно без рамки інакше не отримує клавіш.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    // MARK: Сеанс

    /// Що б не завершило сеанс (панель, рядок меню, вихід, сон, Mac Utils), клавіші відпускаються, поки з’єднання ще живе.
    func releaseInputBeforeStop(of session: StreamSession) {
        session.onWillStop = { [weak self] in self?.releaseEverything() }
    }

    func begin(name: String, settings: StreamSettings) {
        isOpen = true
        isActive = true
        title = name
        translator.macKeys = settings.macKeys
        // Сполучення мови могли змінити між сеансами.
        restoreSystemKeys()
        languageKeys = readInputSourceKeys()
        heldHotKeys = languageKeys.shortcuts.map(\.id) + (settings.macKeys ? [SystemHotKeys.dockHiding] : [])
        translator.language = languageKeys
        releaseMouse()
        // Нове підключення (зокрема з Mac Utils) — збережене налаштування, а не «на весь екран захоплювати».
        mouse = MouseCapture(enabled: captureEnabled)
        lastStats = ""
        scaleNote = ""
        // Область — на сеанс у цьому вікні; інша роздільність потоку — інший екран ПК, стара область уже не про нього.
        let stream = CGSize(width: settings.width, height: settings.height), otherStream = view.streamSize != stream
        view.streamSize = stream
        if otherStream { crop = nil }
        if !isVisible {
            contentAspectRatio = NSSize(width: settings.width, height: settings.height)
            let area = (screen ?? NSScreen.main)?.visibleFrame ?? .zero
            let scale = min(1, area.width * 0.85 / CGFloat(settings.width), area.height * 0.85 / CGFloat(settings.height))
            setContentSize(NSSize(width: CGFloat(settings.width) * scale, height: CGFloat(settings.height) * scale))
            center()
        }
        makeKeyAndOrderFront(nil)
        if settings.window != .window {
            fullMode = settings.window
            // Лише область — звичайне вікно; на весь екран вона йде тільки за бажанням.
            if mode == .window, crop == nil { enter(fullMode) }
        }
    }

    /// Кадри з потоку декодера.
    var frameSink: @Sendable (CMSampleBuffer) -> Void {
        // Єдиний, хто додає кадри, — потік декодера; `flush` з головного потоку клас дозволяє.
        nonisolated(unsafe) let renderer = view.video.sampleBufferRenderer
        return { sample in
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
            renderer.enqueue(sample)
        }
    }

    func show(_ state: SessionState, name: String) {
        title = name
        let live = state == .streaming
        if !live, view.isLive { releaseEverything() }
        let started = live && !view.isLive
        view.isLive = live
        isActive = state.isActive
        updateSystemKeys()
        if started { refreshCover() } else { updateDisplayMode() }
        overlay.show(state, name: name)
        makeFirstResponder(live ? view : nil)
        if live {
            refreshPanel()
            captureIfFullScreen()
        } else {
            hidePanel()
            if case .ended = state {
                view.video.sampleBufferRenderer.flush(removingDisplayedImage: true)
                // Скінчилося, поки вікно сховане: повернеться звичайним, а не поверх усього екрана.
                if hiddenWithApp, mode == .cover { uncover() }
            }
        }
    }

    /// На ПК ту саму програму відкрив інший клієнт: перезапустити з нашими параметрами чи підключитися як є.
    func askRestart(app: String, answer: @escaping (Bool) -> Void) {
        overlay.ask(app: app, answer: answer)
    }

    func show(_ stats: StreamStats) {
        lastStats = stats.line
        updatePanel()
        if !panel.isHidden { placePanel() }
    }

    // MARK: Клавіші

    /// true — подію оброблено, далі вона не йде.
    func handleKey(_ event: NSEvent) -> Bool {
        let mods = Self.mods(event)
        let chord = event.type == .keyDown && mods == [.control, .option, .shift]
        // Повний екран перемикається й без картинки: інакше з вікна без рамки після кінця сеансу не вийти.
        if chord, event.keyCode == 3, !view.isLive {
            if !event.isARepeat { toggleMode() }
            return true
        }
        guard view.isLive else { return false }
        // Вихід, повний екран і захоплення миші — як у Moonlight: ⌃⌥⇧Q, ⌃⌥⇧F і ⌃⌥⇧M.
        if chord, [12, 3, 46].contains(event.keyCode) {
            if event.isARepeat { return true }
            if event.keyCode == 46 {
                releaseKeys()
                toggleMouse()
                return true
            }
            releaseEverything()
            if event.keyCode == 12 { onDisconnect?() } else { toggleMode() }
            return true
        }
        if !keyStateWorks, event.type == .keyDown, !event.isARepeat, keyIsDown(event.keyCode) { keyStateWorks = true }
        switch event.type {
        case .keyDown: send(translator.keyDown(event.keyCode, mods: mods, isRepeat: event.isARepeat))
        case .keyUp: send(translator.keyUp(event.keyCode))
        default: send(translator.flagsChanged(event.keyCode, mods: mods, time: event.timestamp, keys: systemKeyDowns()))
        }
        return true
    }

    /// Win+L на ПК (запасне блокування від Mac Utils): лише поки йде картинка. Утримувані клавіші спершу відпускаються.
    @discardableResult
    func sendWinL() -> Bool {
        guard isOpen, isActive else { return false }
        releaseEverything()
        for (key, down) in [(PCKey.win, true), (PCKey.l, true), (PCKey.l, false), (PCKey.win, false)] { sender.send(key, down: down) }
        return true
    }

    private func send(_ outputs: [KeyTranslator.Output]) {
        for output in outputs {
            switch output {
            case let .press(key): sender.send(key, down: true)
            case let .release(key): sender.send(key, down: false)
            case .mac(.hide):
                releaseEverything()
                hideWithApp()
            case .mac(.minimize):
                releaseEverything()
                if mode == .window { miniaturize(nil) } else { hideWithApp() }
            }
        }
    }

    private var isActive = false
    private var hiddenWithApp = false
    private func hideWithApp() {
        hiddenWithApp = true
        orderOut(nil)
        if mode == .cover, !isActive { uncover() }  // сеансу вже немає: повернеться звичайним
        updateDisplayMode()  // режим не залежить від активності програми: сховали — повертаємо самі
        hideApp()
    }

    /// ⌘Tab і значок у Dock показують програму, але не вікно, прибране через `orderOut`: повертаємо його самі.
    func appBecameActive() {
        (coverage, coverKnown, coverDisplay) = (.none, true, displayID)  // ми попереду — нас ніщо не закриває
        let ended = endedInHiddenSpace
        if hiddenWithApp { makeKeyAndOrderFront(nil) }
        if ended { return }  // вікно вже виходить із власного простору
        screensChanged()  // екрани могли змінитися, поки попереду була інша програма
        // Вікно могло стати ключовим раніше, ніж програма — активною: тоді курсор, сполучення й режим екрана — тут.
        captureIfFullScreen()
        updateSystemKeys()
        updateDisplayMode()
    }

    /// Сеанс скінчився, поки вікно сховане у власному просторі, і вихід звідти ще не почався.
    private var endedInHiddenSpace: Bool { hiddenWithApp && mode == .space && !isActive && !closing && !leavingSpace }

    /// Будь-який показ скасовує «приховано», хоч би звідки він прийшов. Якщо сеанс тим часом скінчився, вікно повертається звичайним.
    override func makeKeyAndOrderFront(_: Any?) {
        let ended = endedInHiddenSpace
        hiddenWithApp = false
        bringToFront()
        if ended { leave() }
    }

    /// Клавіші, кнопки й курсор. Викликається за будь-якої втрати фокуса, приховування й кінця сеансу.
    private func releaseEverything() {
        releaseKeys()
        releaseMouse()
        updateSystemKeys()
        updateDisplayMode()
    }

    // MARK: Мова

    /// Сполучення перемикання мови на Mac (типово ⌃Space): читаються на початку сеансу.
    private var languageKeys = InputSourceKeys(shortcuts: [])
    /// Номери сполучень macOS, які на час фокуса забираємо: мова і ⌥⌘D (Win+D на ПК).
    private var heldHotKeys: [Int] = []
    /// Сполучення macOS вимкнено, поки фокус у вікні з картинкою: натискання приходить сюди — мова йде на ПК як Win+Space.
    private(set) var holdsSystemKeys = false
    /// Що саме вимкнули (лише ті, що були ввімкнені) — це й повертаємо.
    private var takenHotKeys: [Int] = []

    private func updateSystemKeys() {
        let want = view.isLive && isOpen && isKey && isAppActive && !hiddenWithApp && !closing && !systemAway && !heldHotKeys.isEmpty
        guard want != holdsSystemKeys else { return }
        holdsSystemKeys = want
        if want { takenHotKeys = takeHotKeys(heldHotKeys) } else { giveHotKeys(takenHotKeys); takenHotKeys = [] }
        StreamLog.shared.write(want ? "сполучення Mac (мова → Win+Space, ⌥⌘D → Win+D) — на ПК" : "сполучення мови й ⌥⌘D повернено Mac")
    }

    /// Повернути macOS забрані сполучення (вихід із програми, нове підключення).
    func restoreSystemKeys() {
        guard holdsSystemKeys else { return }
        holdsSystemKeys = false
        giveHotKeys(takenHotKeys)
        takenHotKeys = []
    }

    private func releaseKeys() {
        send(translator.releaseAll())
        view.releaseButtons { sender.button($0, down: false) }
    }

    // MARK: Захоплення миші

    private var canCapture: Bool { !isAreaWindow && view.isLive && isKey && isAppActive && !hiddenWithApp && !leavingSpace && !closing }

    /// Лише область, не на весь екран: звичайне вікно Mac — миша вільно йде на сусідні вікна, захоплення не діє.
    private var isAreaWindow: Bool { crop != nil && mode == .window && !inSpace }

    func toggleMouse() {
        guard !isAreaWindow else { return }
        mouse.toggle(canCapture: canCapture)
        captureStore.set(mouse.isEnabled, forKey: Self.captureKey)
        applyMouse()
        StreamLog.shared.write("захоплення миші: \(mouse.isEnabled ? "увімкнено" : "вимкнено")")
        refreshPanel()
    }

    private func refreshPanel() {
        showPanel()
        updatePanel()
        placePanel()
    }

    private func updatePanel() {
        let area = crop.map { "область \(Int($0.width))×\(Int($0.height))" } ?? ""
        panel.update(name: title, stats: [lastStats, scaleNote, area].filter { !$0.isEmpty }.joined(separator: " · "), captured: mouse.isCaptured)
    }

    // MARK: Чіткість: пікселі екрана й потоку

    private func surfaceChanged(_ surface: CGSize) {
        let stream = view.streamSize
        let note = areaNote ?? Self.scaleNote(surface: surface, stream: view.shownSize)
        let points = view.mapper.video.size
        StreamLog.shared.write("поверхня \(Int(surface.width))×\(Int(surface.height)) px (\(Int(points.width.rounded()))×\(Int(points.height.rounded())) pt ×\(Int(backingScaleFactor))), "
            + "потік \(Int(stream.width))×\(Int(stream.height)), " + (note.isEmpty ? "1:1" : note))
        guard note != scaleNote else { return }
        scaleNote = note
        updatePanel()
    }

    // MARK: Файли з Finder

    /// Файли передає Mac Utils (MU Link); окрема MU Stream їх не приймає — лише підказує. Межа GPL: тут лише шляхи.
    var acceptsFiles = false
    var onFiles: ((ControlEvent) -> Void)?
    /// Поточне перетягування: чи Mac Utils сказала «приймаю», скільки елементів і що вже пішло подією `move`.
    private struct Drag { var accepted = false, count: Int, point: StreamPoint?, time: Double }
    private var drag: Drag?
    let dropHint = DropHint()
    /// Годинник подій `move` (тести підміняють).
    var now: () -> Double = { ProcessInfo.processInfo.systemUptime }

    func dragFiles(_ phase: ControlEvent.DragPhase, _ files: [URL], at p: NSPoint) -> NSDragOperation {
        if phase == .exit {
            if let drag { onFiles?(.filesDrag(phase: .exit, count: drag.count, point: nil)) }
            endDrag()
            return []
        }
        guard view.isLive, !files.isEmpty else { return [] }
        guard acceptsFiles else {
            showHint("Файли на ПК передає Mac Utils: відкрийте робочий стіл ПК з неї")
            return []
        }
        // Спершу ввід (курсор ПК за мишею: за ним MU Station вибирає папку), потім подія.
        let point = follow(p)
        if phase == .enter || drag == nil {
            drag = Drag(count: files.count, point: point, time: now())
            onFiles?(.filesDrag(phase: .enter, count: files.count, point: point))
            return []
        }
        guard var current = drag else { return [] }
        let moved = switch (current.point, point) {
        case let (a?, b?): max(abs(a.x - b.x), abs(a.y - b.y)) >= 8
        case (nil, nil): false
        default: true
        }
        if moved, now() - current.time >= 0.2 {
            (current.point, current.time) = (point, now())
            onFiles?(.filesDrag(phase: .move, count: current.count, point: point))
        }
        drag = current
        return current.accepted ? .copy : []
    }

    /// Кидок — лише якщо в цьому перетягуванні Mac Utils уже сказала «приймаю»; інакше Finder поверне значки.
    func dropFiles(_ files: [URL], at p: NSPoint) -> Bool {
        defer { endDrag() }
        guard let drag, drag.accepted, view.isLive, !files.isEmpty else { return false }
        let point = follow(p)
        onFiles?(ControlEvent.filesDropped(files.map(\.path), point: point, session: nil))
        return true
    }

    /// `files-target` від Mac Utils.
    func filesTarget(on: Bool, text: String?) {
        guard drag != nil else { return }
        drag?.accepted = on
        showHint(text)
    }

    /// `files-progress` від Mac Utils: рядок і смужка на панелі; `text == nil` — сховати.
    func filesProgress(text: String?, fraction: Double?, cancel: Bool) {
        panel.files(text: text, fraction: fraction, cancel: cancel)
        if text != nil, view.isLive { refreshPanel() } else if !panel.isHidden { placePanel(); showPanel() }
    }

    var showsFilesProgress: Bool { panel.showsFiles }
    func cancelFilesPressed() { onFiles?(.filesCancel) }

    /// Остання точка, куди вже пішов курсор ПК: періодичні оновлення без руху вводу не дублюють.
    private var followed: NSPoint?

    private func follow(_ p: NSPoint) -> StreamPoint? {
        if p != followed, let position = view.mapper.position(p) {
            sender.move(position)
            followed = p
        }
        return view.mapper.streamPoint(p, stream: view.streamSize)
    }

    private func endDrag() {
        drag = nil
        followed = nil
        showHint(nil)
    }

    private func showHint(_ text: String?) {
        dropHint.show(text)
        guard text != nil else { return }
        let size = dropHint.fittingSize
        let width = min(size.width, content.bounds.width - 40)
        dropHint.frame = NSRect(x: ((content.bounds.width - width) / 2).rounded(), y: 24, width: width, height: size.height)
    }

    // MARK: Режим екрана

    /// Режими екрана; тести підміняють цілком — справжній екран у тестах не перемикається.
    struct DisplaySystem {
        var current: (CGDirectDisplayID) -> DisplayModes.Mode?
        var modes: (CGDirectDisplayID) -> [DisplayModes.Mode]
        var apply: (CGDirectDisplayID, Int32) -> Bool
        /// Екран зараз є серед активних (`CGGetActiveDisplayList`).
        var isOnline: (CGDirectDisplayID) -> Bool = { _ in true }
    }
    nonisolated(unsafe) static var displaySystem = DisplaySystem(current: DisplayModeSystem.current, modes: DisplayModeSystem.modes, apply: DisplayModeSystem.apply,
                                                                 isOnline: DisplayModeSystem.isOnline)
    /// Скільки разів пробувати повернути режим, перш ніж забути запис.
    static let restoreAttempts = 3
    private var failedRestores = 0
    /// Екран перемкнуто на час сеансу: який і з якого режиму.
    private(set) var switchedDisplay: (id: CGDirectDisplayID, original: Int32)?
    /// Відношення точок режиму 1:1 до колишнього (1710 → 1280 pt: 0,75): у ньому все на Mac більше, а плашка сеансу
    /// зменшується на стільки ж — фізично вона та сама, що й без перемикання.
    private var switchedScale: CGFloat = 1
    var panelScale: CGFloat { switchedDisplay != nil && switchedDisplay?.id == displayID ? switchedScale : 1 }

    var displayID: CGDirectDisplayID? {
        (screen ?? NSScreen.main)?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// На весь екран, з картинкою й фокусом — екран у режимі, де пікселі екрана = пікселі потоку (як Moonlight).
    /// Вихід із повного екрана, втрата фокуса, сховане вікно, кінець картинки чи вікна — колишній режим.
    /// Режим тримаємо, поки картинку видно на її екрані, — а не лише поки вікно у фокусі. Інакше кожне клацання на іншому
    /// моніторі, ⌘Tab, оверлей скриншота (Mac Utils, ⌘⇧4) двічі перемикали весь екран: він моргав, вікна Mac
    /// перевпорядковувалися, а снимок робився в одному режимі й показувався в іншому.
    /// «Картинку видно»: вікно на активному просторі свого екрана, показане, програма не схована (і системою: «Сховати» з
    /// Dock, ⌘⌥H з іншої програми) — і для `.cover`, і для `.space`. Не `occlusionState`: непрозорий оверлей скриншота
    /// Mac Utils (рівень `.screenSaver`) робить вікно «оклюдованим», і екран перемикався б посеред вибору області.
    var pictureVisible: Bool { isOnActiveSpace && isVisible && !NSApp.isHidden }
    /// Звичайні вікна інших програм (рівень normal) закривають щонайменше половину картинки: ⌘Tab у браузер на тому ж
    /// екрані. Вищі рівні — оверлеї скриншота, заставка, рядок меню, меню — не рахуються. Поки ми попереду — не закрито.
    private var coverage = MouseWatch.Coverage.none
    private var coveredByOthers: Bool { coverage.covers }
    /// Екран, на якому читали покриття: вікно переїхало (монітор від’єднали) — читання вже не про нього.
    private var coverDisplay: CGDirectDisplayID?
    /// Покриття прочитане після останньої події, що могла його змінити (для повернення режиму й журналу).
    private var coverKnown = false, coverPollPending = false
    private var pictureOnScreen: Bool { pictureVisible && (isAppActive || !coveredByOthers) }
    /// Опитування покриття: поки режим перемкнуто, а попереду інша програма — раз на секунду
    /// (вікно браузера могло з’явитися пізніше, зсунутися чи закритися). Лише `CGWindowList` за межами й рівнем.
    static let coverPoll: TimeInterval = 1
    /// Картинки не видно: режим повертаємо не одразу — свайп туди й назад, ⌘Tab туди й назад за 2 с не перемикають екран.
    static let displayGrace: TimeInterval = 2
    private var offScreenSince: Double?, graceCheckPending = false
    /// Екрани сплять: оклюзія каже «не видно», але перемикати темний екран, щоб на пробудженні перемкнути назад, — зайве.
    private(set) var screensAsleep = false
    func setScreensAsleep(_ asleep: Bool) {
        screensAsleep = asleep
        updateDisplayMode()
    }
    /// Виконати пізніше на головній черзі (тести підставляють свій годинник).
    func schedule(_ delay: TimeInterval, _ work: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(work) }
    }

    /// Перечитати покриття: ми стали неактивні, активувалася інша програма, змінилася оклюзія, почалася картинка.
    /// Незалежно від того, чи режим уже перемкнуто: повернення режиму й журнал — за свіжим читанням.
    private func refreshCover() {
        guard !isAppActive else {
            (coverage, coverKnown, coverDisplay) = (.none, true, displayID)
            return updateDisplayMode()
        }
        coverKnown = false
        let display = displayID
        readCover { [weak self] coverage in
            guard let self, !self.isAppActive else { return }
            (self.coverage, self.coverKnown, self.coverDisplay) = (coverage, true, display)
            self.updateDisplayMode()
        }
    }

    private var displayAllowed: Bool {
        switchesDisplay && mode != .window && !leavingSpace && view.isLive && isOpen && !hiddenWithApp && !closing && !systemAway
    }

    private func updateDisplayMode() {
        // Причини, з якими режим повертається одразу: немає картинки, вікно, вихід із повного екрана, ⌘H, блокування.
        let allowed = displayAllowed
        let onScreen = pictureOnScreen || screensAsleep && switchedDisplay != nil
        if onScreen || !allowed {
            offScreenSince = nil
        } else if switchedDisplay != nil, offScreenSince == nil {
            offScreenSince = now()
        }
        let inGrace = offScreenSince.map { now() - $0 < Self.displayGrace } ?? false
        if inGrace, switchedDisplay?.id == displayID, !graceCheckPending, let since = offScreenSince {
            // Одна відкладена перевірка; прийшла зарано (пішли → повернулися → знову пішли) — планує залишок.
            graceCheckPending = true
            schedule(max(0.05, Self.displayGrace - (now() - since))) { [weak self] in
                self?.graceCheckPending = false
                self?.updateDisplayMode()
            }
        }
        // Нове перемикання (і після перепідключення) — лише коли картинку справді видно й MU Stream попереду (фокус
        // повернувся, клацнули у вікно). Під неактивною програмою — ніколи: покриття там скаче «≥50 %» ↔ «0 %» (вікно
        // іншої програми міняє розмір і місце разом із режимом екрана), і екран моргав кожні 3–6 с (журнал 22.12 09:15).
        // Поки екрани сплять — теж ні (і на інший екран), вмикається на пробудженні.
        let want = allowed && onScreen
        let mayStart = want && isAppActive && !screensAsleep
        if want, !isAppActive, coverKnown, coverDisplay != displayID { refreshCover() }
        defer { pollCoverIfNeeded() }
        let system = Self.displaySystem
        if let switched = switchedDisplay, !(want || allowed && inGrace) || switched.id != displayID {
            // Запис стирається після повернення; не вдалося — ще раз на зміну екранів, пробудження й активацію, але не
            // безмежно. Екрана вже немає — забуваємо одразу: його `forAppOnly` зникло разом із ним.
            if !restore(switched, system) {
                failedRestores += 1
                guard failedRestores >= Self.restoreAttempts else {
                    return StreamLog.shared.write("екран: колишній режим поки не повернувся, спробую ще")
                }
                StreamLog.shared.write("екран: колишній режим не повернувся за \(Self.restoreAttempts) спроби — повернеться з виходом із програми")
            }
            switchedDisplay = nil
            failedRestores = 0
            if !panel.isHidden { placePanel() }
            let back = system.modes(switched.id).first { $0.id == switched.original }.map { "\($0.width)×\($0.height) pt" } ?? "колишній"
            displayLog("екран: повернуто \(back) — \(displayReason(allowed: allowed, onScreen: onScreen, moved: switched.id != displayID)); \(coverNote)")
        }
        guard mayStart, switchedDisplay == nil, let id = displayID, let current = system.current(id),
              let target = DisplayModes.pick(current: current, modes: system.modes(id), stream: (Int(view.streamSize.width), Int(view.streamSize.height)))
        else { return }
        guard system.apply(id, target.id) else { return StreamLog.shared.write("екран: режим \(target.pixelWidth)×\(target.pixelHeight) не ввімкнувся") }
        switchedDisplay = (id, current.id)
        switchedScale = current.width > 0 ? min(1, CGFloat(target.width) / CGFloat(current.width)) : 1
        if !panel.isHidden { placePanel() }
        displayLog("екран: \(target.width)×\(target.height) pt = \(target.pixelWidth)×\(target.pixelHeight) px на час сеансу "
            + "(було \(current.width)×\(current.height) pt = \(current.pixelWidth)×\(current.pixelHeight) px) — MU Stream попереду; \(coverNote)")
    }

    /// Рядки журналу про перемикання режиму (тести читають їх тут).
    var displayLog: (String) -> Void = { StreamLog.shared.write($0) }

    /// Чому режим повернуто — для журналу (l10n: data — рядок журналу).
    private func displayReason(allowed: Bool, onScreen: Bool, moved: Bool) -> String {
        if moved { return "вікно на іншому екрані" }
        if !switchesDisplay { return "перемикання вимкнено" }
        if mode == .window || leavingSpace { return "вихід із повного екрана" }
        if !view.isLive { return "немає картинки" }
        if !isOpen || closing { return "вікно закрито" }
        if hiddenWithApp { return "сховано" }
        if systemAway { return "екран блокування" }
        if !pictureVisible { return "картинку не видно (інший простір, сховано системою)" }
        if !isAppActive, coveredByOthers { return "закрито вікнами інших програм" }
        return "картинки не видно"
    }

    /// Покриття для журналу: частка й власник верхнього вікна — лише bundle id, без назв вікон (l10n: data).
    private var coverNote: String {
        let owner = coverage.top.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier ?? "pid \($0)" }
        return "покриття \(Int((coverage.fraction * 100).rounded())) %" + (owner.map { ", згори \($0)" } ?? "")
    }

    private func pollCoverIfNeeded() {
        guard coverPollWanted, !coverPollPending else { return }
        coverPollPending = true
        schedule(Self.coverPoll) { [weak self] in
            guard let self else { return }
            self.coverPollPending = false
            guard self.coverPollWanted else { return }
            self.refreshCover()
        }
    }
    /// Опитування має сенс, лише поки картинку видно й екрани не сплять: появу картинки й так ловлять події
    /// (`appHiddenChanged`, `spaceChanged`, `setScreensAsleep`). Режим перемкнуто — чи не закрили. Повернутий режим під
    /// іншою програмою не вмикається зовсім, тож і опитувати нема чого.
    private var coverPollWanted: Bool {
        displayAllowed && !isAppActive && pictureVisible && !screensAsleep && switchedDisplay != nil
    }

    /// Колишній режим — лише цього екрана й за id: загальне `CGRestorePermanentDisplayConfiguration` зачепило б інші
    /// екрани й дзеркало прихованого екрана Mac Utils. Екрана вже немає — повертати нічого (true).
    private func restore(_ switched: (id: CGDirectDisplayID, original: Int32), _ system: DisplaySystem) -> Bool {
        guard system.isOnline(switched.id) else {
            StreamLog.shared.write("екран: його вже немає — режим повертати нікуди")
            return true
        }
        return system.apply(switched.id, switched.original)
    }

    /// Зміна екранів, пробудження: повернути режим, якщо минулого разу не вдалося.
    func retryDisplayMode() { updateDisplayMode() }

    /// Екран блокування чи інший користувач (`true`) і повернення (`false`).
    private(set) var systemAway = false
    func setSystemAway(_ away: Bool) {
        guard away != systemAway else { return }
        systemAway = away
        updateSystemKeys()
        updateDisplayMode()
    }

    @objc func toggleDisplaySwitching(_: Any?) {
        captureStore.set(!switchesDisplay, forKey: Self.switchDisplayKey)
        StreamLog.shared.write(switchesDisplay ? "роздільність екрана Mac перемикається на весь екран" : "роздільність екрана Mac не перемикається")
        updateDisplayMode()
    }

    /// Вихід із програми: повернути все, що забрали на час сеансу.
    func restoreSessionHolds() {
        restoreSystemKeys()
        if let switched = switchedDisplay, restore(switched, Self.displaySystem) { switchedDisplay = nil; failedRestores = 0 }
    }

    /// Порожньо — 1:1 (до пікселя); інакше «масштаб ×1,34».
    static func scaleNote(surface: CGSize, stream: CGSize) -> String {
        guard stream.width > 0, abs(surface.width - stream.width) > 1 || abs(surface.height - stream.height) > 1 else { return "" }
        let ratio = surface.width / stream.width
        return "масштаб ×" + String(format: "%.2f", Double(ratio)).replacingOccurrences(of: ".", with: ",")
    }

    // MARK: Лише область (етап 0)

    /// Показана частина стола на цей сеанс — до закриття вікна; nil — увесь стіл. Потік і роздільність не змінюються.
    private(set) var crop: CGRect? {
        didSet { if crop != oldValue { cropChanged() } }
    }

    /// Рядок від `win-window-area` → область. Не вийшло — текст для людини.
    @discardableResult
    func showArea(_ text: String) -> String? {
        switch StreamCrop.parse(text, stream: view.streamSize) {
        case let .success(rect):
            let first = crop == nil
            // Звичайний розмір рахується до зміни області: за ним вікно вирішує, яким йому стати.
            nextNatural = StreamCrop.naturalSize(text, area: rect, stream: view.streamSize)
            areaText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if crop == rect { cropChanged() } else { crop = rect }
            if first, mode != .window { leave() }
            return nil
        case .failure(.noArea): return "Немає області: потрібні x, y, ширина й висота — рядок MU-AREA від win-window-area."
        case .failure(.empty): return "Область порожня або поза екраном ПК."
        case .failure(.badScreen): return "Розмір екрана ПК у рядку — нульовий."
        }
    }

    @objc func showWholeDesk(_: Any?) { crop = nil }

    /// «Показати лише область…»: поле для рядка від утиліти. Буфер обміну самі не читаємо — вставляє людина (⌘V).
    @objc func showAreaPrompt(_: Any?) {
        guard isOpen else { return }
        releaseEverything()
        let alert = NSAlert()
        alert.messageText = "Показати лише область"
        alert.informativeText = "Вставте рядок MU-AREA, який надрукувала win-window-area на ПК (або x, y, ширину й висоту в пікселях ПК)."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 460, height: 24))
        field.placeholderString = "MU-AREA x=640 y=120 w=1280 h=900 screen=2560x1664"
        field.stringValue = crop == nil ? "" : areaText
        alert.accessoryView = field
        alert.addButton(withTitle: "Показати")
        alert.addButton(withTitle: "Весь стіл")
        alert.addButton(withTitle: "Скасувати")
        alert.window.initialFirstResponder = field
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            guard let problem = showArea(field.stringValue) else { return }
            let error = NSAlert()
            error.messageText = "Область не показано"
            error.informativeText = problem
            error.runModal()
        case .alertSecondButtonReturn:
            crop = nil
        default:
            break
        }
    }

    private func cropChanged() {
        view.crop = crop
        let stream = view.streamSize
        StreamLog.shared.write(crop.map { "область: \(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height)) з \(Int(stream.width))×\(Int(stream.height))" }
            ?? "область: увесь стіл")
        updatePanel()
        if !panel.isHidden { placePanel() }
        // На весь екран вікно не чіпаємо: пропорції області воно візьме, коли повернеться.
        if inSpace { cropChangedInSpace = true; return }
        guard mode == .window else { windowedFrame = windowedFrame.map(frameForShown); return }
        releaseMouse()
        let old = frame  // зміна стилю сама зменшує рамку на висоту заголовка
        applyStyle()
        contentAspectRatio = view.shownSize
        setFrame(reachable(frameForShown(old)), display: true)
        updateAreaNote()
    }

    // MARK: Розмір вікна з областю: як у звичайної програми

    /// Останній вставлений рядок — для поля вводу.
    private var areaText = ""
    /// Розмір області в точках, за якого елементи програми — звичайного розміру (`StreamCrop.naturalSize`); нова область і
    /// та, за якою вікно вже стоїть.
    private var nextNatural = CGSize.zero, natural = CGSize.zero
    /// У скільки разів людина збільшила чи зменшила вікно проти звичайного розміру; наступна область — так само.
    private var areaZoom: CGFloat = 1
    /// Ширина, яку поставили ми: інша — розмір міняла людина.
    private var placedWidth: CGFloat = 0
    /// Рамка вікна з усім столом: «Весь стіл» повертає її.
    private var deskFrame: NSRect?

    /// Рамка для того, що показано зараз. Область: елементи програми звичайного розміру, а завеликій для екрана Mac —
    /// найбільше, що влазить. Весь стіл: як було до області.
    private func frameForShown(_ old: NSRect) -> NSRect {
        guard crop != nil else {
            defer { (deskFrame, natural, areaZoom, placedWidth) = (nil, .zero, 1, 0) }
            contentMinSize = Self.minSize
            guard let deskFrame else { return fittedToShown(old) }
            // Той самий стіл — рівно колишня рамка; інша роздільність потоку — колишня ширина за новими пропорціями.
            let content = NSWindow.contentRect(forFrameRect: deskFrame, styleMask: Self.windowStyle).size, shown = view.shownSize
            let same = shown.height > 0 && content.height > 0 && abs(content.width / content.height / (shown.width / shown.height) - 1) < 0.01
            return same ? deskFrame : fittedToShown(deskFrame)
        }
        guard nextNatural.width > 0, nextNatural.height > 0, let visible = currentScreen?.visible else { return fittedToShown(old) }
        if natural.width == 0 {
            deskFrame = old
        } else if abs(old.width - placedWidth) > 1 {
            areaZoom = old.width / natural.width
        }
        natural = nextNatural
        let ratio = natural.height / natural.width
        let width = min(natural.width * areaZoom, visible.width, visible.height / ratio).rounded()
        let size = NSSize(width: width, height: (width * ratio).rounded())
        placedWidth = width
        let least = min(Self.minSize.width, natural.width)
        contentMinSize = NSSize(width: least.rounded(), height: (least * ratio).rounded())
        // Верх на місці, але все вікно — на екрані.
        return NSRect(x: min(max((old.midX - size.width / 2).rounded(), visible.minX), visible.maxX - size.width),
                      y: min(max((old.maxY - size.height).rounded(), visible.minY), visible.maxY - size.height), width: size.width, height: size.height)
    }

    private static let minSize = NSSize(width: 600, height: 375)

    /// Наскільки вікно з областю більше чи менше за звичайний розмір програми; звичайний — порожньо; без області — nil.
    private var areaNote: String? {
        guard crop != nil, natural.width > 0, view.mapper.video.width > 0 else { return nil }
        let ratio = view.mapper.video.width / natural.width
        return abs(ratio - 1) < 0.01 ? "" : "×" + String(format: "%.2f", Double(ratio)).replacingOccurrences(of: ".", with: ",") + " від звичайного розміру"
    }

    private func updateAreaNote() {
        content.layoutSubtreeIfNeeded()
        guard let note = areaNote, note != scaleNote else { return }
        scaleNote = note
        updatePanel()
    }

    private var cropChangedInSpace = false

    // MARK: Без заголовка, поки показано лише область

    /// Стиль звичайного вікна: з областю картинка заходить під рядок заголовка, а сам він схований.
    private var normalStyle: NSWindow.StyleMask { crop == nil ? Self.windowStyle : Self.windowStyle.union(.fullSizeContentView) }
    /// Рядок заголовка з трьома кнопками (його тримає AppKit; окремого API, щоб сховати його разом із місцем, немає).
    private var titlebar: NSView? { standardWindowButton(.closeButton)?.superview?.superview }
    /// Чи видно рядок заголовка.
    private(set) var showsTitlebar = true

    private func applyStyle() {
        if styleMask != normalStyle { styleMask = normalStyle }
        titleVisibility = crop == nil ? .visible : .hidden
        showTitlebar(crop == nil)
    }

    /// Схований рядок не перехоплює клацань: угорі картинки — заголовок і меню самої програми на ПК. Тому ж вікно тоді
    /// не можна й зсунути — лише за показаний рядок.
    private func showTitlebar(_ on: Bool) {
        showsTitlebar = on
        titlebar?.isHidden = !on
        isMovable = on
        view.titlebarHeight = on && crop != nil && mode == .window && !inSpace ? titlebarHeight : 0
        if !panel.isHidden { placePanel() }
    }

    private var titlebarHeight: CGFloat { NSWindow.frameRect(forContentRect: .zero, styleMask: Self.windowStyle).height }

    /// Миша торкнулася верхнього краю вікна (чи зайшла згори) — рядок із кнопками; пішла нижче чи з вікна — сховати.
    private func hoverTitlebar(_ p: NSPoint?, entered: Bool) {
        guard crop != nil, mode == .window, !inSpace else { return }
        let height = titlebarHeight
        let on = p.map { $0.y < (showsTitlebar ? height + 4 : entered ? height : 3) } ?? false
        if on != showsTitlebar { showTitlebar(on) }
    }

    /// Рамка звичайного вікна з пропорціями показаного (області чи стола): ширина та сама, верх на місці; не влазить — менше.
    private func fittedToShown(_ old: NSRect) -> NSRect {
        let shown = view.shownSize, content = NSWindow.contentRect(forFrameRect: old, styleMask: normalStyle).size
        guard shown.width > 0, shown.height > 0, content.width > 0, let visible = currentScreen?.visible else { return old }
        let bar = old.height - content.height, ratio = shown.height / shown.width
        let width = min(content.width, visible.width * 0.85, (visible.height * 0.85 - bar) / ratio)
        let size = NSSize(width: width.rounded(), height: (width * ratio).rounded() + bar)
        return NSRect(x: (old.midX - size.width / 2).rounded(), y: (old.maxY - size.height).rounded(), width: size.width, height: size.height)
    }

    /// «Реальний розмір (1:1)»: вікно, у якому кожен піксель потоку — піксель екрана. Не влазить — найбільше, що влазить.
    @objc func actualSize(_: Any?) {
        guard mode == .window, let visible = currentScreen?.visible else { return }
        let points = CGSize(width: view.shownSize.width / backingScaleFactor, height: view.shownSize.height / backingScaleFactor)
        let title = frame.height - contentRect(forFrameRect: frame).height
        let fit = min(1, visible.width / points.width, (visible.height - title) / points.height)
        let size = NSSize(width: (points.width * fit).rounded(.down), height: (points.height * fit).rounded(.down))
        var next = frameRect(forContentRect: NSRect(origin: .zero, size: size))
        next.origin = NSPoint(x: min(max(frame.midX - next.width / 2, visible.minX), visible.maxX - next.width),
                              y: min(max(frame.maxY - next.height, visible.minY), visible.maxY - next.height))
        setFrame(next, display: true)
        if fit < 1 { StreamLog.shared.write("реальний розмір не влазить в екран: ×" + String(format: "%.2f", Double(fit))) }
    }


    private func captureIfFullScreen() {
        mouse.windowReady(fullScreen: mode != .window, canCapture: canCapture)
        applyMouse()
    }

    private func releaseMouse() {
        mouse.release()
        applyMouse()
    }

    private func applyMouse() {
        view.isCaptured = mouse.isCaptured
        watchWhileNeeded()
        guard mouse.isCaptured != cursorGrabbed else { return }
        cursorGrabbed = mouse.isCaptured
        grabCursor(cursorGrabbed)
        if cursorGrabbed {
            watch = MouseWatch(moves: systemMoves(), received: view.moves)
            (overlays, captureNumber) = ([], captureNumber + 1)
            readOverlays()
        }
        refreshPanel()  // захоплено — нагадати, як відпустити; відпущено — повернути кнопки
    }

    /// Сторож працює, поки курсор захоплено або віддано macOS: інакше не дізнатися, що Mission Control закрито.
    /// Відпустили з будь-якого стану — зупиняється.
    private func watchWhileNeeded() {
        let watching = mouse.isCaptured || mouse.isSuspended
        if watching, watchTimer == nil {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkMouse() } }
            RunLoop.main.add(timer, forMode: .common)
            watchTimer = timer
        } else if !watching {
            watchTimer?.invalidate()
            watchTimer = nil
        }
    }
    var isWatching: Bool { watchTimer != nil }

    /// Рухи миші не доходять до вікна або його накрила система.
    func checkMouse() {
        ticks += 1
        if ticks % 2 == 0 { readOverlays() }  // двічі на секунду досить
        if cursorGrabbed, watch.isLost(moves: systemMoves(), received: view.moves, overlays: overlays) { suspendMouse() }
        if mouse.isSuspended { releaseLiftedKeys() }
    }

    /// Поки курсор у macOS, клавіші можуть відпустити там, де нас не чути (Mission Control забирає клавіатуру).
    private func releaseLiftedKeys() {
        if keyStateWorks {
            send(translator.releaseLifted(isDown: keyIsDown, mods: heldMods()))
        } else if watch.isCovered(by: overlays) {
            // Перевірити нема чим, але вікно точно накрите: клавіатура однаково не в нас.
            send(translator.releaseAll())
        }
    }

    private func readOverlays() {
        let number = captureNumber
        systemOverlays { [weak self] found in
            guard let self, number == captureNumber else { return }
            (overlays, rereadOnReturn) = (found, false)
            watch.saw(found)
        }
    }

    /// Сторож: курсор віддати, клавіші лишити. Якщо він помилився, затиснута в грі клавіша не має відпуститися на ПК.
    /// Кнопки миші відпускаються: їх відпускання однаково прийде не до нас.
    private func suspendMouse() {
        guard cursorGrabbed else { return }
        view.releaseButtons { sender.button($0, down: false) }
        mouse.suspend()
        applyMouse()
        StreamLog.shared.write("курсор віддано macOS")
    }

    /// Блокування екрана, заставка, сон екрана, інший користувач чи простір: macOS повідомила сама, і відпускання клавіш
    /// до нас уже не дійде.
    func systemNeedsCursor() {
        guard cursorGrabbed else { return }
        releaseKeys()
        suspendMouse()
    }

    /// Простір змінився. Якщо вікно на ньому, це ми самі зайшли на весь екран.
    func spaceChanged() {
        if !isOnActiveSpace { systemNeedsCursor() }
        updateDisplayMode()
    }

    private static func mods(_ event: NSEvent) -> MacMods {
        let f = event.modifierFlags
        var out: MacMods = []
        if f.contains(.command) { out.insert(.command) }
        if f.contains(.shift) { out.insert(.shift) }
        if f.contains(.control) { out.insert(.control) }
        if f.contains(.option) { out.insert(.option) }
        return out
    }

    func windowDidResignKey(_: Notification) { releaseEverything() }
    /// Програма неактивна: курсор потрібен Mac, хоч би чи встигло вікно втратити фокус.
    func appResignedActive() {
        releaseEverything()
        refreshCover()
    }
    /// Активувалася якась програма (і не з MU Stream: з іншого монітора в браузер на нашому екрані) — перечитати покриття.
    func otherAppActivated() { refreshCover() }
    /// Оклюзія — лише привід перечитати: сама вона «не видно» не означає (оверлей скриншота непрозорий).
    func windowDidChangeOcclusionState(_: Notification) { refreshCover() }
    /// Програму сховала чи показала система (Dock, ⌘⌥H з іншої програми): `appResignedActive` тоді може й не прийти.
    func appHiddenChanged() { updateDisplayMode() }

    /// Над картинкою — звичайне вікно іншої програми? Читаємо список вікон не на головному потоці.
    func readCover(_ done: @escaping (MouseWatch.Coverage) -> Void) {
        guard let top = NSScreen.screens.first?.frame.maxY, windowNumber > 0 else { return done(.none) }
        let number = CGWindowID(windowNumber), area = CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
        // Свої вікна й системний скриншот (⌘⇧4/⌘⇧5): рівень його вікон не перевірено наживо — не рахуємо їх зовсім.
        let skip = Set([ProcessInfo.processInfo.processIdentifier]
            + NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.screencaptureui").map(\.processIdentifier))
        Self.overlayQueue.async {
            let coverage = MouseWatch.coverage(Self.windowsAbove(number), except: skip, over: area)
            DispatchQueue.main.async { done(coverage) }
        }
    }
    func windowDidBecomeKey(_: Notification) {
        captureIfFullScreen()
        updateSystemKeys()
        updateDisplayMode()
    }

    // MARK: Панель

    private func placePanel() {
        panel.scale = panelScale
        let size = panel.fittingSize
        // Нижче вирізу (смуга вирізу — поточного режиму екрана), інакше панель сховається за ним.
        let top = (10 * panel.scale).rounded() + (mode == .cover ? currentScreen?.safeTop ?? 0 : view.titlebarHeight)
        panel.frame = NSRect(x: ((content.bounds.width - size.width) / 2).rounded(), y: content.bounds.height - size.height - top, width: size.width, height: size.height)
        view.panelFrame = view.convert(panel.frame, from: content)
    }

    private func showPanel() {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if self?.panel.showsFiles != true { self?.hidePanel() } }  // прогрес файлів — видно, доки йде
        }
        guard panel.isHidden else { return }
        panel.isHidden = false
        updatePanel()
        placePanel()
    }

    private func hidePanel() {
        hideTimer?.invalidate()
        panel.isHidden = true
        view.panelFrame = nil
    }

    func windowDidResize(_: Notification) {
        if !panel.isHidden { placePanel() }
        if cursorGrabbed, centerCursor() { view.skipsNextMove = true }
    }

    // MARK: Повний екран

    /// Вибраний у параметрах спосіб для ⌃⌥⇧F.
    private var fullMode = StreamSettings.WindowMode.space
    /// Спосіб, яким увійшли зараз: зелена кнопка просить власний простір, вибору в параметрах не змінює.
    private var wanted = StreamSettings.WindowMode.space

    func toggleMode() {
        if mode == .window { enter(fullMode) } else { leave() }
    }

    private func enter(_ new: StreamSettings.WindowMode) {
        wanted = new
        guard let area = currentScreen else { return }
        if !Self.needsCover(new, safeTop: area.safeTop) {
            if !inSpace { toggleSpace() }
            return
        }
        mode = .cover
        windowedFrame = frame
        coverSystemBars(true)
        fill(area.frame)
        makeKeyAndOrderFront(nil)
    }

    /// Власний простір macOS завжди лишає смугу вирізу чорною; під виріз заходить лише вікно без рамки (так само робить Moonlight).
    static func needsCover(_ wanted: StreamSettings.WindowMode, safeTop: CGFloat) -> Bool { wanted == .cover || safeTop > 0 }

    /// Весь екран разом зі смугою вирізу.
    func fill(_ area: NSRect) {
        freeAspect()
        styleMask = [.borderless]
        setFrame(area, display: true)
    }

    /// Під’єднали чи від’єднали монітор, закрили кришку, змінили масштаб: вікно займає новий екран цілком, а спосіб
    /// вибирається заново. Зі схованим вікном чи з іншою програмою попереду спосіб зміниться після повернення.
    @objc func screensChanged() {
        // Попереду інша програма: старе читання покриття — про колишній кадр чи екран. Не повертаємо режим за ним, а
        // перечитуємо, коли вікно вже стоїть на своєму місці.
        if !isAppActive { coverKnown = false }
        defer { if !isAppActive { refreshCover() } }
        updateDisplayMode()  // повернути режим, якщо минулого разу екран зник
        if let (saved, time) = placeAfterRestore {
            // Щойно повернули режим екрана: тепер розміри екранів справжні — місце вікна рахуємо ще раз.
            // Лише першу зміну екранів і лише одразу: пізніше людина могла вже пересунути вікно.
            placeAfterRestore = nil
            if mode == .window, now() - time < 2 { setFrame(reachable(saved), display: true) }
        }
        guard mode != .window, let area = currentScreen else { return }
        let cover = Self.needsCover(wanted, safeTop: area.safeTop)
        if mode == .cover {
            setFrame(area.frame, display: true)
            if !panel.isHidden { placePanel() }
        }
        // Курсор у macOS (екран блокування): зміна способу захопила б його знову. Повернеться — перевіримо.
        guard cover != (mode == .cover), isAppActive, !hiddenWithApp, !closing, !leavingSpace, !mouse.isSuspended else { return }
        if cover {
            coverAfterExit = true
            toggleSpace()
        } else {
            leave()
            enter(wanted)
        }
    }

    /// Зелена кнопка й меню «Вікно» приходять сюди напряму.
    override func toggleFullScreen(_: Any?) {
        if mode == .cover { leave() } else if inSpace { toggleSpace() } else { enter(.space) }
    }

    private func leave() {
        if inSpace { toggleSpace(); return }
        guard mode == .cover else { return }
        uncover()
        makeKeyAndOrderFront(nil)
    }

    /// Звичайне вікно на колишньому місці; на екран не виводить.
    private func uncover() {
        coverSystemBars(false)
        let switched = switchedDisplay != nil
        mode = .window
        applyStyle()
        contentAspectRatio = view.shownSize
        if let windowedFrame {
            setFrame(reachable(windowedFrame), display: true)
            // Режим екрана щойно повернуто, а AppKit дізнається про це пізніше (`didChangeScreenParameters`).
            if switched, switchedDisplay == nil { placeAfterRestore = (windowedFrame, now()) }
        }
    }

    /// Звичайне вікно після повернення режиму екрана: поставити на місце, коли AppKit оновить екрани.
    private var placeAfterRestore: (NSRect, Double)?

    private static let windowStyle: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]

    /// Те саме місце, а якщо його екрана вже немає — посередині поточного.
    private func reachable(_ saved: NSRect) -> NSRect {
        guard let current = currentScreen?.visible else { return saved }
        return Self.reachable(saved, titleBar: saved.height - contentRect(forFrameRect: saved).height, handle: titlebarHeight, screens: screenAreas.map(\.visible), current: current)
    }

    static func reachable(_ saved: NSRect, titleBar: CGFloat, handle: CGFloat? = nil, screens: [NSRect], current: NSRect) -> NSRect {
        // Рахується рядок заголовка: без нього вікно не перетягнути, навіть якщо знизу видно його край. `handle` — його
        // висота, коли він поверх картинки (вікно лише з областю).
        let grip = handle ?? titleBar
        let bar = NSRect(x: saved.minX, y: saved.maxY - grip, width: saved.width, height: grip)
        if screens.contains(where: { let part = $0.intersection(bar); return part.width >= min(100, bar.width) && part.height >= grip / 2 }) { return saved }
        let content = NSSize(width: saved.width, height: saved.height - titleBar)
        let scale = min(1, current.width * 0.85 / content.width, current.height * 0.85 / content.height)
        let size = NSSize(width: (content.width * scale).rounded(), height: (content.height * scale).rounded() + titleBar)
        return NSRect(x: (current.midX - size.width / 2).rounded(), y: (current.midY - size.height / 2).rounded(), width: size.width, height: size.height)
    }

    /// Знімає прив’язку до пропорцій ПК: на весь екран вікно має заповнити екран, картинку вписує `PointerMapper`.
    private func freeAspect() { resizeIncrements = NSSize(width: 1, height: 1) }

    func windowWillEnterFullScreen(_: Notification) {
        freeAspect()
        showTitlebar(true)  // у власному просторі рядок показує й ховає macOS разом зі смугою меню
        view.titlebarHeight = 0
    }

    private var coverAfterExit = false, leavingSpace = false
    func windowDidEnterFullScreen(_: Notification) {
        mode = .space
        wanted = .space  // хоч би як увійшли: інакше наступна перевірка екрана перевела б вікно в режим без рамки
        StreamLog.shared.write("повний екран: власний простір")
        // macOS увімкнула його в обхід `toggleFullScreen` на екрані з вирізом — переходимо на весь екран самі.
        guard !closing, let area = currentScreen, Self.needsCover(.space, safeTop: area.safeTop) else { return }
        coverAfterExit = true
        toggleSpace()
    }
    func windowWillExitFullScreen(_: Notification) {
        leavingSpace = true
        releaseMouse()
        updateDisplayMode()
    }
    func windowDidExitFullScreen(_: Notification) {
        mode = .window
        let old = frame
        applyStyle()
        contentAspectRatio = view.shownSize
        let cover = coverAfterExit
        (coverAfterExit, leavingSpace) = (false, false)
        if closing { super.close(); return }
        let place = reachable(cropChangedInSpace ? frameForShown(old) : old)
        cropChangedInSpace = false
        if place != frame { setFrame(place, display: true) }
        if cover { enter(wanted) } else { makeKeyAndOrderFront(nil) }
    }
    func windowDidFailToExitFullScreen(_: NSWindow) {
        (coverAfterExit, leavingSpace) = (false, false)
        if closing { super.close() }
    }

    /// З власного простору спершу вийти: інакше після закриття macOS повертає вікно на екран.
    private var closing = false
    override func close() {
        guard inSpace else { return super.close() }
        guard !closing else { return }
        closing = true
        releaseEverything()
        toggleSpace()
    }
    func windowDidFailToEnterFullScreen(_: NSWindow) {
        StreamLog.shared.write("повний екран: macOS відмовила, відкриваю поверх екрана")
        enter(.cover)
    }

    /// Вікно без рамки для macOS «невідоме» (`AXUnknown`), і перемикачі вікон (⌥Tab у Mac Utils, AltTab) його пропускають.
    /// Це звичайне вікно програми, лише на весь екран.
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { mode == .cover ? .standardWindow : super.accessibilitySubrole() }

    /// Вікну без рамки macOS сама не дозволяє ні ⌘W, ні ⌘M, ні вихід із повного екрана. ⌘M ховає програму, як і під час сеансу.
    override func performClose(_ sender: Any?) {
        if mode == .cover { close() } else { super.performClose(sender) }
    }
    override func performMiniaturize(_ sender: Any?) {
        if mode == .cover { hideWithApp() } else { super.performMiniaturize(sender) }
    }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(actualSize(_:)) { return mode == .window && isOpen }
        if item.action == #selector(showAreaPrompt(_:)) { return isOpen }
        if item.action == #selector(showWholeDesk(_:)) { return crop != nil }
        if item.action == #selector(toggleDisplaySwitching(_:)) {
            item.state = switchesDisplay ? .on : .off
            return true
        }
        if mode == .cover, [#selector(performClose(_:)), #selector(performMiniaturize(_:)), #selector(toggleFullScreen(_:))].contains(item.action) { return true }
        return super.validateMenuItem(item)
    }

    func windowShouldClose(_: NSWindow) -> Bool { true }
    func windowWillClose(_: Notification) {
        crop = nil
        closing = false
        hiddenWithApp = false
        isOpen = false
        releaseEverything()
        if mode == .cover { coverSystemBars(false); mode = .window }
        applyStyle()
        onClose?()
    }

    // MARK: Система — те, що видно на екрані; тести це підміняють

    struct ScreenArea: Equatable { var frame, visible: NSRect, safeTop: CGFloat }
    private static func area(_ screen: NSScreen) -> ScreenArea { ScreenArea(frame: screen.frame, visible: screen.visibleFrame, safeTop: screen.safeAreaInsets.top) }

    var currentScreen: ScreenArea? { (screen ?? NSScreen.main).map(Self.area) }
    var screenAreas: [ScreenArea] { NSScreen.screens.map(Self.area) }
    var isAppActive: Bool { NSApp.isActive }
    var inSpace: Bool { styleMask.contains(.fullScreen) }
    func toggleSpace() { super.toggleFullScreen(nil) }
    /// Без `disableProcessSwitching` і `disableHideApplication`: ⌘Tab і ⌘H мають працювати й тут.
    static let coverOptions: NSApplication.PresentationOptions = [.hideDock, .hideMenuBar]
    func coverSystemBars(_ on: Bool) { NSApp.presentationOptions = on ? Self.coverOptions : [] }
    var isKey: Bool { isKeyWindow }
    /// Курсор стоїть посередині картинки, поки його захоплено: клацання не потрапить в інше вікно.
    func grabCursor(_ on: Bool) {
        if on {
            NSCursor.hide()
            view.skipsNextMove = centerCursor()
            CGAssociateMouseAndMouseCursorPosition(0)
        } else {
            CGAssociateMouseAndMouseCursorPosition(1)
            NSCursor.unhide()
        }
    }
    /// true — курсор переставлено.
    func centerCursor() -> Bool {
        // Екран 0 — той, від якого рахує CoreGraphics; у нього вісь Y згори вниз.
        guard let top = NSScreen.screens.first?.frame.maxY, MouseCapture.needsWarp(NSEvent.mouseLocation, in: frame) else { return false }
        CGWarpMouseCursorPosition(CGPoint(x: frame.midX, y: top - frame.midY))
        // Після перестановки macOS чверть секунди не пускає рухи миші; повторна прив’язка знімає паузу (так роблять GLFW і Wine).
        CGAssociateMouseAndMouseCursorPosition(1)
        if cursorGrabbed { CGAssociateMouseAndMouseCursorPosition(0) }
        return true
    }
    func keyIsDown(_ code: UInt16) -> Bool { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(code)) }
    func heldMods() -> MacMods {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        var mods: MacMods = []
        if flags.contains(.maskCommand) { mods.insert(.command) }
        if flags.contains(.maskShift) { mods.insert(.shift) }
        if flags.contains(.maskControl) { mods.insert(.control) }
        if flags.contains(.maskAlternate) { mods.insert(.option) }
        return mods
    }
    /// Скільки рухів миші побачила macOS. Дозволів не потребує.
    /// Скільки клавіш натиснуто в системі: ⌘Tab чи глобальне сполучення Mac Utils вікно не бачить, але лічильник росте.
    func systemKeyDowns() -> UInt64 { UInt64(CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown)) }
    /// Сполучення macOS; тести підміняють цілком, щоб не чіпати справжні.
    struct HotKeySystem {
        var read: () -> InputSourceKeys
        var take: ([Int]) -> [Int]
        var give: ([Int]) -> Void
    }
    nonisolated(unsafe) static var hotKeySystem = HotKeySystem(read: SystemHotKeys.inputSourceKeys, take: SystemHotKeys.take, give: SystemHotKeys.give)
    private func readInputSourceKeys() -> InputSourceKeys { Self.hotKeySystem.read() }
    private func takeHotKeys(_ ids: [Int]) -> [Int] { Self.hotKeySystem.take(ids) }
    private func giveHotKeys(_ ids: [Int]) { Self.hotKeySystem.give(ids) }
    func systemMoves() -> UInt32 {
        [CGEventType.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            .reduce(0) { $0 &+ CGEventSource.counterForEventType(.hidSystemState, eventType: $1) }
    }
    /// Вікна Dock і Центру сповіщень над нашим (`MouseWatch.overlays`). Читаються у фоні, відповідь — на головному потоці.
    func systemOverlays(_ done: @escaping (Set<Int>) -> Void) {
        guard let top = NSScreen.screens.first?.frame.maxY, windowNumber > 0 else { return done([]) }
        let number = CGWindowID(windowNumber), area = CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
        Self.overlayQueue.async {
            let found = Self.readOverlays(above: number, area: area)
            DispatchQueue.main.async { done(found) }
        }
    }
    private static let overlayQueue = DispatchQueue(label: "MU Stream: вікна системи", qos: .utility)
    private nonisolated static func readOverlays(above number: CGWindowID, area: CGRect) -> Set<Int> {
        let owners = Set(["com.apple.dock", "com.apple.notificationcenterui"].flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).map(\.processIdentifier)
        })
        guard !owners.isEmpty else { return [] }
        return MouseWatch.overlays(windowsAbove(number), owners: owners, over: area)
    }
    /// Вікна над нашим: межі, рівень, прозорість, власник — без назв (дозвіл на запис екрана не потрібен).
    private nonisolated static func windowsAbove(_ number: CGWindowID) -> [MouseWatch.Window] {
        guard let list = CGWindowListCopyWindowInfo(.optionOnScreenAboveWindow, number) as? [[CFString: Any]] else { return [] }
        return list.compactMap { info -> MouseWatch.Window? in
            guard let number = info[kCGWindowNumber] as? Int, let owner = info[kCGWindowOwnerPID] as? Int32,
                  let bounds = (info[kCGWindowBounds] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { return nil }
            return MouseWatch.Window(number: number, owner: owner, layer: info[kCGWindowLayer] as? Int ?? 0,
                                     alpha: info[kCGWindowAlpha] as? Double ?? 1, bounds: bounds)
        }
    }
    func bringToFront() { super.makeKeyAndOrderFront(nil) }
    func hideApp() { NSApp.hide(nil) }
}

/// Поверх картинки: що відбувається або чому скінчилося.
final class OverlayView: NSView {
    private let heading = NSTextField(labelWithString: ""), detail = NSTextField(wrappingLabelWithString: "")
    private let pin = NSTextField(labelWithString: ""), spinner = NSProgressIndicator()
    private lazy var retry = NSButton(title: "Спробувати ще раз", target: self, action: #selector(retryPressed))
    private lazy var closeButton = NSButton(title: "Закрити", target: self, action: #selector(closePressed))
    var onRetry: (() -> Void)?
    var onClose: (() -> Void)?
    /// Поки питаємо, кнопки відповідають на питання.
    private var asking: ((Bool) -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0x1B / 255, green: 0x20 / 255, blue: 0x26 / 255, alpha: 1).cgColor
        appearance = NSAppearance(named: .darkAqua)
        heading.font = .systemFont(ofSize: 18, weight: .bold)
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center
        detail.preferredMaxLayoutWidth = 400
        pin.font = .monospacedDigitSystemFont(ofSize: 44, weight: .bold)
        pin.setAccessibilityLabel("Код для Sunshine")
        spinner.style = .spinning
        spinner.controlSize = .small
        retry.keyEquivalent = "\r"
        let buttons = NSStackView(views: [closeButton, retry])
        buttons.setHuggingPriority(.required, for: .horizontal)
        let stack = NSStackView(views: [spinner, heading, pin, detail, buttons])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
                                     stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40)])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with event: NSEvent) {}

    func show(_ state: SessionState, name: String) {
        asking = nil
        retry.keyEquivalent = "\r"
        isHidden = state == .streaming
        var code = "", title = "Підключаюся до «\(name)»", text = "", ended = false, failed = false
        switch state {
        case .idle, .checking: text = "Перевіряю, чи ПК на місці…"
        case let .pairing(value): (title, code, text) = ("Зв’язати з «\(name)»", value, "Відкрийте Sunshine на ПК → PIN і введіть цей код. Ім’я пристрою — будь-яке, наприклад MU Stream.")
        case .launching: text = "ПК відкриває робочий стіл…"
        case let .connecting(stage): text = "З’єднуюся: \(stage)…"
        case .waitingForVideo: text = "Чекаю на перший кадр…"
        case .streaming: break
        case let .ended(reason):
            ended = true
            switch reason {
            case .user: title = "Відключено"
            case .host: (title, text) = ("ПК завершив сеанс", "Робочий стіл закрито на ПК.")
            case let .failed(failure): (title, text, failed) = ("Сеанс перервано", failure.message, true)
            }
        }
        heading.stringValue = title
        detail.stringValue = text
        detail.isHidden = text.isEmpty
        pin.stringValue = code
        pin.isHidden = code.isEmpty
        spinner.isHidden = ended
        if ended { spinner.stopAnimation(nil) } else { spinner.startAnimation(nil) }
        retry.isHidden = !ended
        retry.title = failed ? "Спробувати ще раз" : "Підключитися знову"
        closeButton.title = ended ? "Закрити" : "Скасувати"
    }

    func ask(app: String, answer: @escaping (Bool) -> Void) {
        asking = answer
        isHidden = false
        heading.stringValue = "На ПК уже відкрито з іншими параметрами. Перезапустити?"
        detail.stringValue = "«\(app)» на ПК відкрив інший клієнт, наприклад Moonlight. Перезапуск поставить роздільність MU Stream, але закриє програму на ПК: незбережене в ній загубиться."
        (detail.isHidden, pin.isHidden, spinner.isHidden) = (false, true, true)
        spinner.stopAnimation(nil)
        (retry.isHidden, retry.title, closeButton.title) = (false, "Перезапустити", "Підключитися як є")
        retry.keyEquivalent = ""  // закриття програми на ПК — лише свідомим натисканням
    }

    @objc private func retryPressed() { answered(true) ?? onRetry?() }
    @objc private func closePressed() { answered(false) ?? onClose?() }

    /// nil — питання немає.
    private func answered(_ restart: Bool) -> Void? {
        guard let asking else { return nil }
        self.asking = nil
        (heading.stringValue, detail.stringValue, retry.isHidden, spinner.isHidden) = ("Запускаю", restart ? "Закриваю програму на ПК і відкриваю знову…" : "Під’єднуюся…", true, false)
        spinner.startAnimation(nil)
        closeButton.title = "Скасувати"
        retry.keyEquivalent = "\r"
        asking(restart)
        return ()
    }
}
