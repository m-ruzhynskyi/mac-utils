import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import MUCore
import MUDesign

/// «Поверх всех» для любого окна (⌃⌥P): macOS не даёт поднять чужое окно над остальными,
/// поэтому поверх показывается живая копия окна (ScreenCaptureKit) — с настраиваемой прозрачностью.
/// Клик по копии переключает на настоящее окно.
@MainActor
package final class WindowPin: ObservableObject {
    package static let shared = WindowPin()

    @Published package private(set) var pins: [PinnedWindow] = []

    /// Последняя чужая программа впереди: панель Mac Utils сама выходит вперёд, а закрепить просят окно под ней.
    private var lastOther: NSRunningApplication?
    private var activationObserver: Any?

    package func sync() {
        let center = HotKeyCenter.shared
        guard UserDefaults.standard.bool(forKey: Pref.windowPin) else {
            center.unregister(id: HotKeyID.windowPin)
            unpinAll()
            if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
            activationObserver = nil
            lastOther = nil
            return
        }
        trackOtherApps()
        center.register(id: HotKeyID.windowPin, keyCode: kVK_ANSI_P, modifiers: controlKey | optionKey) {
            AppRouter.shared.runHotKey(HotKeyID.windowPin)
        }
    }

    private func trackOtherApps() {
        guard activationObserver == nil else { return }
        noteActive(NSWorkspace.shared.frontmostApplication)
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.noteActive(app) }
        }
    }

    private func noteActive(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        lastOther = app
    }

    /// Чьё окно закреплять.
    package enum Target: Equatable {
        case app(pid_t)
        /// Впереди окно самого Mac Utils: копию своего окна не делаем.
        case ownWindow
        case none
    }

    /// `front` — программа впереди, `last` — последняя чужая. Из панели Mac Utils впереди он сам, поэтому берём `last`;
    /// по ⌃⌥P и из меню — только то, что действительно впереди.
    package nonisolated static func target(front: pid_t?, own: pid_t, last: pid_t?, fromPanel: Bool) -> Target {
        if let front, front != own { return .app(front) }
        if fromPanel { return last.map { .app($0) } ?? .none }
        return front == own ? .ownWindow : .none
    }

    package func toggleFocused(fromPanel: Bool = false) {
        let last = lastOther.flatMap { $0.isTerminated ? nil : $0.processIdentifier }
        let target = Self.target(front: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                 own: ProcessInfo.processInfo.processIdentifier, last: last, fromPanel: fromPanel)
        Log.window.notice("Поверх всех: вызов из \(fromPanel ? "панели" : "сочетания или меню", privacy: .public), цель \(String(describing: target), privacy: .public), закреплено \(self.pins.count)")
        if target == .ownWindow {
            Toast.show(L("Окно Mac Utils закрепить нельзя. Перейдите к окну другой программы"), symbol: "pin.slash", tint: .orange)
            return
        }
        guard case .app(let pid) = target, let app = NSRunningApplication(processIdentifier: pid),
              let window = WindowTiler.focusedWindow(of: pid), let id = AXWindowID.of(window) else {
            Toast.show(L("Нет активного окна"), symbol: "pin.slash", tint: .orange)
            return
        }
        if let pin = pins.first(where: { $0.windowID == id }) {
            unpin(pin)
            return
        }
        guard Permissions.screenRecording else {
            Toast.show(L("Нужно разрешение «Запись экрана»"), symbol: "exclamationmark.triangle.fill", tint: .orange)
            return
        }
        let pin = PinnedWindow(windowID: id, element: window, app: app)
        pins.append(pin)
        Task {
            do {
                try await pin.start()
                Toast.show(L("«%@» поверх всех. Снять — ⌃⌥P", "\(app.localizedName ?? L("Окно"))"), symbol: "pin.fill", tint: .blue)
            } catch is CancellationError {
                // Закрепление сняли (повторное ⌃⌥P) ещё до конца запуска: копию не оставляем, ошибки нет.
                unpin(pin)
            } catch {
                unpin(pin)
                Log.window.error("Поверх всех: не удалось закрепить: \(error.localizedDescription, privacy: .public)")
                Toast.show(L("Не удалось закрепить окно"), symbol: "exclamationmark.triangle.fill", tint: .orange)
            }
        }
    }

    package func unpin(_ pin: PinnedWindow) {
        pin.stop()
        pins.removeAll { $0 === pin }
    }

    package func unpinAll() {
        for pin in pins { pin.stop() }
        pins.removeAll()
    }
}

/// Одна закреплённая копия окна.
@MainActor
package final class PinnedWindow: NSObject, ObservableObject, Identifiable, SCStreamOutput, SCStreamDelegate {
    package let windowID: CGWindowID
    package let element: AXUIElement
    package let app: NSRunningApplication
    package let title: String

    @Published package var opacity: Double {
        didSet { panel?.alphaValue = opacity }
    }

    private var stream: SCStream?
    private var panel: NSPanel?
    private let layer = CALayer()
    private var poll: Timer?
    /// Закрепление снято: после любого `await` в `start()` это надо проверять, иначе возникнет «осиротевшая» копия.
    package private(set) var isStopped = false
    /// Копия сейчас скрыта (программа окна впереди): захват замедлен.
    private var isHiddenCopy = false
    private var lastFrame: CGRect = .zero
    private var observer: Any?
    private let queue = DispatchQueue(label: "macutils.pin")

    package init(windowID: CGWindowID, element: AXUIElement, app: NSRunningApplication) {
        self.windowID = windowID
        self.element = element
        self.app = app
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value)
        let name = (value as? String).flatMap { $0.isEmpty ? nil : $0 }
        title = [app.localizedName, name].compactMap { $0 }.joined(separator: " — ")
        let saved = UserDefaults.standard.double(forKey: Pref.windowPinOpacity)
        opacity = saved > 0 ? saved : 1
        super.init()
    }

    package func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard !isStopped else { throw CancellationError() }
        guard let window = content.windows.first(where: { $0.windowID == windowID }),
              let frame = WindowTiler.frame(of: element) else { throw CocoaError(.featureUnsupported) }
        lastFrame = frame
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let stream = SCStream(filter: filter, configuration: configuration(for: frame), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        guard !isStopped else {
            try? await stream.stopCapture()
            throw CancellationError()
        }
        self.stream = stream
        makePanel(frame: frame)
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateVisibility() }
        }
        let poll = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        RunLoop.main.add(poll, forMode: .common)
        self.poll = poll
        updateVisibility()
    }

    package func stop() {
        isStopped = true
        poll?.invalidate()
        poll = nil
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        let stream = self.stream
        self.stream = nil
        Task { try? await stream?.stopCapture() }
        panel?.orderOut(nil)
        panel = nil
    }

    package func setOpacity(_ value: Double) {
        opacity = value
        UserDefaults.standard.set(value, forKey: Pref.windowPinOpacity)
    }

    /// Когда программа активна, её настоящее окно и так сверху — копию прячем.
    private func updateVisibility() {
        guard let panel else { return }
        let hidden = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
        if hidden {
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardlessOnScreen()
        }
        // Копия скрыта — кадры никому не нужны: захват 30 к/с без дела только греет Mac.
        if hidden != isHiddenCopy {
            isHiddenCopy = hidden
            if let stream {
                let config = configuration(for: lastFrame)
                Task { try? await stream.updateConfiguration(config) }
            }
        }
    }

    /// Окно двигают или меняют размер — копия следует за ним.
    private func follow() {
        guard app.isTerminated == false else {
            WindowPin.shared.unpin(self)
            return
        }
        guard let frame = WindowTiler.frame(of: element) else {
            WindowPin.shared.unpin(self)
            return
        }
        guard frame != lastFrame else { return }
        let resized = frame.size != lastFrame.size
        lastFrame = frame
        panel?.setFrame(Self.cocoaRect(frame), display: true)
        if resized, let stream {
            let config = configuration(for: frame)
            Task { try? await stream.updateConfiguration(config) }
        }
    }

    private func configuration(for frame: CGRect) -> SCStreamConfiguration {
        let scale = NSScreen.screens.first { $0.frame.intersects(Self.cocoaRect(frame)) }?.backingScaleFactor ?? 2
        let config = SCStreamConfiguration()
        config.width = Int(frame.width * scale)
        config.height = Int(frame.height * scale)
        config.showsCursor = false
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(PinFrameRate.fps(hidden: isHiddenCopy)))
        config.queueDepth = 4
        if #available(macOS 14.2, *) { config.ignoreShadowsSingleWindow = true }
        return config
    }

    private func makePanel(frame: CGRect) {
        let panel = PinPanel(contentRect: Self.cocoaRect(frame), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.alphaValue = opacity
        let view = PinView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer?.addSublayer(layer)
        view.layer?.cornerRadius = 10
        view.layer?.masksToBounds = true
        layer.frame = view.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer.contentsGravity = .resize
        view.pin = self
        panel.contentView = view
        self.panel = panel
    }

    /// Клик по копии — к настоящему окну.
    package func activateOriginal() {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        app.activate()
    }

    package func menu() -> NSMenu {
        let menu = NSMenu()
        let header = NSMenuItem(title: L("Прозрачность"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for value in [1.0, 0.85, 0.7, 0.5, 0.3] {
            let item = ClosureMenuItem(title: "\(Int(value * 100)) %") { [weak self] in self?.setOpacity(value) }
            item.state = abs(opacity - value) < 0.01 ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: L("Открепить")) { [weak self] in
            guard let self else { return }
            WindowPin.shared.unpin(self)
        })
        return menu
    }

    /// AX-координаты (от верхнего левого угла главного экрана) → координаты Cocoa.
    package static func cocoaRect(_ rect: CGRect) -> NSRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: - SCStream

    package nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return }
        let box = SurfaceBox(surface: surface)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self?.layer.contents = box.surface
                CATransaction.commit()
            }
        }
    }

    package nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                WindowPin.shared.unpin(self)
            }
        }
    }
}

private struct SurfaceBox: @unchecked Sendable {
    package let surface: IOSurface
}

private final class PinPanel: NSPanel {
    package override var canBecomeKey: Bool { false }
}

@MainActor
private final class PinView: NSView {
    package weak var pin: PinnedWindow?

    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    package override func mouseDown(with event: NSEvent) {
        pin?.activateOriginal()
    }

    package override func rightMouseDown(with event: NSEvent) {
        guard let menu = pin?.menu() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

/// Пункт меню с замыканием вместо target/action.
package final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    package init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    package required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

/// Частота захвата копии «поверх всех»: пока копия скрыта, достаточно изредка (чтобы при показе не было пустого кадра).
package enum PinFrameRate {
    package static let visibleFPS = 30
    package static let hiddenFPS = 1

    package static func fps(hidden: Bool) -> Int { hidden ? hiddenFPS : visibleFPS }
}
