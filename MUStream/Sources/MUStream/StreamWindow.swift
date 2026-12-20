import AppKit
import AVFoundation
import MUStreamCore
import MUStreamEngine

/// Вікно сеансу. Клавіші отримує саме, без перехоплення й без «Універсального доступу».
final class StreamWindow: NSWindow, NSWindowDelegate {
    private let content = NSView()
    private let view = VideoView(frame: .zero)
    private let panel = SessionPanel()
    private let overlay = OverlayView()
    private var translator = KeyTranslator()
    private var sender: any InputSink
    private var mode = StreamSettings.WindowMode.window
    private var windowedFrame: NSRect?
    private var hideTimer: Timer?
    private var lastStats = ""

    var onDisconnect: (() -> Void)?
    var onRetry: (() -> Void)?
    var onClose: (() -> Void)?

    init(sender: any InputSink = InputSender()) {
        self.sender = sender
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                   backing: .buffered, defer: true)
        title = "MU Stream"
        isReleasedWhenClosed = false
        collectionBehavior = [.fullScreenPrimary, .managed]
        contentMinSize = NSSize(width: 480, height: 300)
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
        view.onMove = { [weak self] in self?.sender.move($0) }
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
        view.onTopEdge = { [weak self] near in if near { self?.showPanel() } }
        panel.onFullScreen = { [weak self] in self?.toggleMode() }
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
        title = name
        translator.macKeys = settings.macKeys
        view.streamSize = CGSize(width: settings.width, height: settings.height)
        if !isVisible {
            contentAspectRatio = NSSize(width: settings.width, height: settings.height)
            let area = (screen ?? NSScreen.main)?.visibleFrame ?? .zero
            let scale = min(1, area.width * 0.85 / CGFloat(settings.width), area.height * 0.85 / CGFloat(settings.height))
            setContentSize(NSSize(width: CGFloat(settings.width) * scale, height: CGFloat(settings.height) * scale))
            center()
        }
        makeKeyAndOrderFront(nil)
        if settings.window != .window, mode == .window { enter(settings.window) }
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
        view.isLive = live
        overlay.show(state, name: name)
        makeFirstResponder(live ? view : nil)
        if live {
            panel.update(name: name, stats: "")
            showPanel()
        } else {
            hidePanel()
            if case .ended = state { view.video.sampleBufferRenderer.flush(removingDisplayedImage: true) }
        }
    }

    func show(_ stats: StreamStats) {
        lastStats = stats.line
        panel.update(name: title, stats: lastStats)
        if !panel.isHidden { placePanel() }
    }

    // MARK: Клавіші

    /// true — подію оброблено, далі вона не йде.
    func handleKey(_ event: NSEvent) -> Bool {
        guard view.isLive else { return false }
        let mods = Self.mods(event)
        // Вихід і повний екран — як у Moonlight: ⌃⌥⇧Q і ⌃⌥⇧F.
        if event.type == .keyDown, mods == [.control, .option, .shift], event.keyCode == 12 || event.keyCode == 3 {
            releaseEverything()
            if !event.isARepeat { event.keyCode == 12 ? onDisconnect?() : toggleMode() }
            return true
        }
        switch event.type {
        case .keyDown: send(translator.keyDown(event.keyCode, mods: mods, isRepeat: event.isARepeat))
        case .keyUp: send(translator.keyUp(event.keyCode))
        default: send(translator.flagsChanged(event.keyCode, mods: mods, time: event.timestamp))
        }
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

    private var hiddenWithApp = false
    private func hideWithApp() {
        hiddenWithApp = true
        orderOut(nil)
        NSApp.hide(nil)
    }

    /// ⌘Tab і значок у Dock показують програму, але не вікно, прибране через `orderOut`: повертаємо його самі.
    func returnIfHidden() {
        guard hiddenWithApp else { return }
        hiddenWithApp = false
        makeKeyAndOrderFront(nil)
    }

    private func releaseEverything() {
        send(translator.releaseAll())
        view.releaseButtons { sender.button($0, down: false) }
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

    // MARK: Панель

    private func placePanel() {
        let size = panel.fittingSize
        let top = 10 + (mode == .cover ? screen?.safeAreaInsets.top ?? 0 : 0)  // нижче вирізу, інакше панель сховається за ним
        panel.frame = NSRect(x: ((content.bounds.width - size.width) / 2).rounded(), y: content.bounds.height - size.height - top, width: size.width, height: size.height)
        view.panelFrame = view.convert(panel.frame, from: content)
    }

    private func showPanel() {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.hidePanel() } }
        guard panel.isHidden else { return }
        panel.isHidden = false
        panel.update(name: title, stats: lastStats)
        placePanel()
    }

    private func hidePanel() {
        hideTimer?.invalidate()
        panel.isHidden = true
        view.panelFrame = nil
    }

    func windowDidResize(_: Notification) { if !panel.isHidden { placePanel() } }

    // MARK: Повний екран

    private var fullMode = StreamSettings.WindowMode.space

    func toggleMode() {
        if mode == .window { enter(fullMode) } else { leave() }
    }

    private func enter(_ new: StreamSettings.WindowMode) {
        fullMode = new
        guard let screen = screen ?? NSScreen.main else { return }
        if new == .space, !Self.needsCover(safeTop: screen.safeAreaInsets.top) {
            if !styleMask.contains(.fullScreen) { super.toggleFullScreen(nil) }
            return
        }
        mode = .cover
        windowedFrame = frame
        coverSystemBars(true)
        fill(screen)
        makeKeyAndOrderFront(nil)
    }

    /// Власний простір macOS завжди лишає смугу вирізу чорною; під виріз заходить лише вікно без рамки (так само робить Moonlight).
    static func needsCover(safeTop: CGFloat) -> Bool { safeTop > 0 }

    /// Весь екран разом зі смугою вирізу.
    func fill(_ screen: NSScreen) {
        freeAspect()
        styleMask = [.borderless]
        setFrame(screen.frame, display: true)
    }

    /// Під’єднали чи від’єднали монітор, змінили масштаб: вікно поверх екрана займає новий екран цілком.
    @objc private func screensChanged() {
        guard mode == .cover, let screen = screen ?? NSScreen.main else { return }
        setFrame(screen.frame, display: true)
        if !panel.isHidden { placePanel() }
    }

    /// Зелена кнопка й меню «Вікно» приходять сюди напряму.
    override func toggleFullScreen(_ sender: Any?) {
        if styleMask.contains(.fullScreen) { super.toggleFullScreen(sender) } else if mode == .cover { leave() } else { enter(.space) }
    }

    private func leave() {
        if styleMask.contains(.fullScreen) { toggleFullScreen(nil); return }
        guard mode == .cover else { return }
        coverSystemBars(false)
        mode = .window
        styleMask = [.titled, .closable, .miniaturizable, .resizable]
        contentAspectRatio = view.streamSize
        if let windowedFrame { setFrame(windowedFrame, display: true) }
        makeKeyAndOrderFront(nil)
    }

    /// Знімає прив’язку до пропорцій ПК: на весь екран вікно має заповнити екран, картинку вписує `PointerMapper`.
    private func freeAspect() { resizeIncrements = NSSize(width: 1, height: 1) }

    func windowWillEnterFullScreen(_: Notification) { freeAspect() }

    private func coverSystemBars(_ on: Bool) { NSApp.presentationOptions = on ? [.hideDock, .hideMenuBar] : [] }

    private var coverAfterExit = false
    func windowDidEnterFullScreen(_: Notification) {
        mode = .space
        StreamLog.shared.write("повний екран: власний простір")
        // macOS увімкнула його в обхід `toggleFullScreen` на екрані з вирізом — переходимо на весь екран самі.
        guard !closing, let screen, Self.needsCover(safeTop: screen.safeAreaInsets.top) else { return }
        coverAfterExit = true
        super.toggleFullScreen(nil)
    }
    func windowDidExitFullScreen(_: Notification) {
        mode = .window
        contentAspectRatio = view.streamSize
        let cover = coverAfterExit
        coverAfterExit = false
        if closing { super.close() } else if cover { enter(.space) } else { makeKeyAndOrderFront(nil) }
    }
    func windowDidFailToExitFullScreen(_: NSWindow) { if closing { super.close() } }

    /// З власного простору спершу вийти: інакше після закриття macOS повертає вікно на екран.
    private var closing = false
    override func close() {
        guard styleMask.contains(.fullScreen) else { return super.close() }
        guard !closing else { return }
        closing = true
        releaseEverything()
        toggleFullScreen(nil)
    }
    func windowDidFailToEnterFullScreen(_: NSWindow) {
        StreamLog.shared.write("повний екран: macOS відмовила, відкриваю поверх екрана")
        enter(.cover)
    }

    func windowShouldClose(_: NSWindow) -> Bool { true }
    func windowWillClose(_: Notification) {
        closing = false
        hiddenWithApp = false
        releaseEverything()
        if mode == .cover { coverSystemBars(false); mode = .window; styleMask = [.titled, .closable, .miniaturizable, .resizable] }
        onClose?()
    }
}

/// Поверх картинки: що відбувається або чому скінчилося.
final class OverlayView: NSView {
    private let heading = NSTextField(labelWithString: ""), detail = NSTextField(wrappingLabelWithString: "")
    private let pin = NSTextField(labelWithString: ""), spinner = NSProgressIndicator()
    private lazy var retry = NSButton(title: "Спробувати ще раз", target: self, action: #selector(retryPressed))
    private lazy var closeButton = NSButton(title: "Закрити", target: self, action: #selector(closePressed))
    var onRetry: (() -> Void)?
    var onClose: (() -> Void)?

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

    @objc private func retryPressed() { onRetry?() }
    @objc private func closePressed() { onClose?() }
}
