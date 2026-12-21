import AppKit
import MUDesign
import ApplicationServices
import MUPCStatus

/// Moonlight-qt на этом Mac: запуск через `open -n`, `quit` бинарником. Рамка окна — из списка окон WindowServer
/// (`CGWindowListCopyWindowInfo`, без запросов к Moonlight, кэш 1 с). Accessibility — только чтобы перенести окно
/// (по нажатию и при смене мониторов): AX-запрос ждёт главный поток Moonlight, а на главном потоке Mac Utils — перехват клавиатуры.
@MainActor
package final class MoonlightApp: MoonlightControlling {
    package nonisolated static let bundleID = "com.moonlight-stream.Moonlight"

    package init() {}

    /// Все процессы Moonlight: `quit <хост>` запускает второй экземпляр с тем же bundle id.
    private var instances: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).filter { !$0.isTerminated }
    }
    private var running: NSRunningApplication? { instances.first }
    private var frameCache: (at: Date, frame: CGRect?)?

    private var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) }

    package var isRunning: Bool { running != nil }
    package var isInstalled: Bool { appURL != nil }

    package func activate() { running?.activate() }

    /// `/usr/bin/open -n -a Moonlight --args stream …`: `-n` — иначе запущенному Moonlight аргументы не доходят.
    package func launch(_ openArguments: [String]) -> Bool {
        run("/usr/bin/open", openArguments)
    }

    package func quit(_ arguments: [String]) {
        guard let exe = appURL?.appendingPathComponent("Contents/MacOS/Moonlight").path,
              FileManager.default.isExecutableFile(atPath: exe) else { return }
        _ = run(exe, arguments)
    }

    /// Закрыть все экземпляры; кто не закрылся за 2 с (завис) — принудительно.
    package func terminate() {
        let apps = instances
        guard !apps.isEmpty else { return }
        for app in apps { app.terminate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            for app in apps where !app.isTerminated { app.forceTerminate() }
        }
        frameCache = nil
    }

    @discardableResult
    private func run(_ path: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run(); return true } catch { return false }
    }

    // MARK: - Окно стрима (Accessibility)

    /// Самое большое обычное окно Moonlight.
    private func streamWindow() -> AXUIElement? {
        guard AXIsProcessTrusted(), let pid = running?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        return windows.max { (Self.frame(of: $0)?.size.area ?? 0) < (Self.frame(of: $1)?.size.area ?? 0) }
    }

    /// Настоящее окно стрима из списка окон WindowServer, без AX. Кэш 1 с. Для переноса и выбора монитора.
    package func streamWindowFrame() -> CGRect? {
        if let cache = frameCache, Date().timeIntervalSince(cache.at) < 1 { return cache.frame }
        let pids = Set(instances.map(\.processIdentifier))
        let frame = pids.isEmpty ? nil : Self.largestWindow(of: pids).map { Self.appKit($0) }
        frameCache = (Date(), frame)
        return frame
    }

    /// Для плашки: окно, а если его нет и Moonlight впереди (полноэкранный стрим в своём Space) — экран под курсором:
    /// Moonlight держит курсор на своём экране.
    package func overlayFrame() -> CGRect? {
        let pids = Set(instances.map(\.processIdentifier))
        let front = NSWorkspace.shared.frontmostApplication.map { pids.contains($0.processIdentifier) } ?? false
        return Self.streamFrame(window: streamWindowFrame(), moonlightFront: front, screenUnderMouse: (NSScreen.withMouse ?? NSScreen.main)?.frame)
    }

    /// Окно, а если его нет и Moonlight впереди — экран, на котором он.
    package nonisolated static func streamFrame(window: CGRect?, moonlightFront: Bool, screenUnderMouse: CGRect?) -> CGRect? {
        window ?? (moonlightFront ? screenUnderMouse : nil)
    }

    /// Рамка (координаты CG) окна стрима у этих процессов — как детектор клавиатуры Moonlight (#231, 1d22ab1):
    /// все окна (`.optionAll`: полноэкранный стрим живёт в своём Space), любой слой (SDL поднимает полноэкранное окно
    /// выше слоя 0), не меньше 100 pt. Сначала окна на экране (`kCGWindowIsOnscreen`): спрятанное окно Qt
    /// «Подключение…» остаётся в списке и не должно перебить стрим. На экране нет ни одного (стрим в другом Space) —
    /// самое большое из всех.
    package nonisolated static func largestWindow(of pids: Set<pid_t>, list: [[String: Any]]? = nil) -> CGRect? {
        let windows = list ?? (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
        let candidates = windows.compactMap { w -> (onscreen: Bool, rect: CGRect)? in
            guard let pid = w[kCGWindowOwnerPID as String] as? Int, pids.contains(pid_t(pid)),
                  let bounds = w[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.width >= 100, rect.height >= 100 else { return nil }
            // Ключа нет — окна нет на экране (так отдаёт WindowServer).
            return ((w[kCGWindowIsOnscreen as String] as? Bool) ?? false, rect)
        }
        let onscreen = candidates.filter(\.onscreen)
        return (onscreen.isEmpty ? candidates : onscreen).map(\.rect).max { $0.width * $0.height < $1.width * $1.height }
    }

    package func place(on screen: DesktopScreen, mode: MoonlightPreset.DisplayMode) -> Bool {
        frameCache = nil
        guard let window = streamWindow() else { return false }
        let fullscreen = Self.bool(window, "AXFullScreen") == true
        if fullscreen {
            // Из полноэкранного Space окно не двигается: выйти, перенести, вернуться.
            AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                guard let self, let w = self.streamWindow() else { return }
                self.move(w, to: screen, mode: mode)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, kCFBooleanTrue)
                }
            }
            return true
        }
        move(window, to: screen, mode: mode)
        if mode == .fullscreen { AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanTrue) }
        return true
    }

    private func move(_ window: AXUIElement, to screen: DesktopScreen, mode: MoonlightPreset.DisplayMode) {
        let current = Self.frame(of: window).map { Self.appKit($0) } ?? CGRect(origin: .zero, size: screen.frame.size)
        let target = Self.target(for: current, on: screen, mode: mode)
        var origin = Self.ax(target).origin, size = target.size
        if let p = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p) }
        if let s = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s) }
    }

    /// Куда встать окну (AppKit): без рамки и весь экран — весь монитор; окно — тот же размер по центру (не больше монитора).
    package nonisolated static func target(for window: CGRect, on screen: DesktopScreen, mode: MoonlightPreset.DisplayMode) -> CGRect {
        switch mode {
        case .borderless, .fullscreen: return screen.frame
        case .windowed:
            let size = CGSize(width: min(window.width, screen.frame.width), height: min(window.height, screen.frame.height))
            return CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2, width: size.width, height: size.height)
        }
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &s) == .success,
              let pv = p, let sv = s else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(pv as! AXValue, .cgPoint, &point), AXValueGetValue(sv as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func bool(_ e: AXUIElement, _ attr: String) -> Bool? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return nil }
        return v as? Bool
    }

    /// AX (начало — левый верхний угол основного экрана) ↔ AppKit (левый нижний).
    package nonisolated static func appKit(_ r: CGRect, mainHeight: CGFloat? = nil) -> CGRect {
        let h = mainHeight ?? MainActor.assumeIsolated { NSScreen.screens.first?.frame.height ?? 0 }
        return CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    package nonisolated static func ax(_ r: CGRect, mainHeight: CGFloat? = nil) -> CGRect { appKit(r, mainHeight: mainHeight) }
}

private extension CGSize { var area: CGFloat { width * height } }

extension DesktopScreen {
    /// Мониторы Mac сейчас.
    @MainActor
    package static func current() -> [DesktopScreen] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
            let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
            let modes = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []).map {
                DesktopScreen.Mode(width: $0.pixelWidth, height: $0.pixelHeight, flags: $0.ioFlags)
            }
            return DesktopScreen(id: id, name: screen.localizedName, frame: screen.frame, scale: screen.backingScaleFactor,
                                 isBuiltin: CGDisplayIsBuiltin(id) != 0, native: DesktopScreen.native(of: modes))
        }
    }
}
