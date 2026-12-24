import AppKit
import MUCore
import MUDesign

/// Набор мониторов и положения окон для него (без UI — для тестов).
package enum WindowLayoutRules {
    /// Подпись набора мониторов: порядок не важен.
    package static func signature(_ displays: [String]) -> String {
        displays.sorted().joined(separator: "+")
    }

    /// Ключ окна: программа и заголовок; одинаковые заголовки нумеруются.
    package static func keys(bundleID: String, titles: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return titles.map { title in
            let base = "\(bundleID)|\(title)"
            let count = seen[base, default: 0]
            seen[base] = count + 1
            return count == 0 ? base : "\(base)#\(count)"
        }
    }
}

/// Запоминает, где стояли окна при каждом наборе мониторов, и расставляет их обратно,
/// когда этот набор снова подключён (например, ноутбук вернулся к внешнему монитору).
@MainActor
package final class WindowMemory: ObservableObject {
    package static let shared = WindowMemory()

    /// Программа, чьи окна опросить.
    package struct AppRef: Sendable {
        package let bundleID: String
        package let pid: pid_t
    }

    /// Окно программы: ключ, рамка (координаты AX) и элемент AX (в тестах — nil).
    package struct WindowRef: @unchecked Sendable {
        package let key: String
        package let frame: CGRect
        package let element: AXUIElement?

        package init(key: String, frame: CGRect, element: AXUIElement? = nil) {
            self.key = key
            self.frame = frame
            self.element = element
        }
    }

    package struct Frame: Codable, Equatable, Sendable {
        package var x, y, width, height: Double
        package var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
        package init(_ rect: CGRect) {
            x = rect.minX; y = rect.minY; width = rect.width; height = rect.height
        }
    }

    @Published package private(set) var layouts: [String: [String: Frame]] = [:]
    @Published package private(set) var lastRestored = 0

    private var timer: Timer?
    private var observer: Any?
    /// После смены мониторов система двигает окна сама — какое-то время не сохраняем.
    var quietUntil = Date.distantPast
    private var currentSignature = ""
    /// Опрос окон других программ (Accessibility) и запись файла — вне главного потока: программа, которая не отвечает
    /// (Windows App переподключает сеанс), иначе останавливала бы весь Mac Utils вместе с его перехватами клавиш.
    private let queue = DispatchQueue(label: "macutils.window-memory", qos: .utility)
    private(set) var collecting = false
    /// «Запомнить сейчас» нажали во время сбора — повторить после него.
    private var forcedAgain = false
    /// Расстановок в очереди: пока не закончилась последняя, промежуточные места окон не запоминаем.
    private(set) var restoring = 0
    /// Сколько раз «Забыть»: собранное до него не сохраняем.
    private var forgotten = 0
    /// Окна программ — подменяются в тестах. Зовётся в `queue`.
    package nonisolated(unsafe) var collect: @Sendable ([AppRef]) -> [WindowRef] = { WindowMemory.windows(of: $0) }

    /// Другой файл — в тестах (не трогать сохранённое пользователем).
    package var fileOverride: URL?

    private var file: URL {
        if let fileOverride { return fileOverride }
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mac Utils", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("window-layouts.json")
    }

    package func sync() {
        let enabled = UserDefaults.standard.bool(forKey: Pref.windowMemory) && Permissions.accessibility
        if enabled, timer == nil {
            if let data = try? Data(contentsOf: file),
               let saved = try? JSONDecoder().decode([String: [String: Frame]].self, from: data) {
                layouts = saved
            }
            currentSignature = Self.currentSignature()
            let timer = Timer(timeInterval: 20, repeats: true) { _ in
                MainActor.assumeIsolated { WindowMemory.shared.snapshot() }
            }
            timer.tolerance = 4
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            observer = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { WindowMemory.shared.screensChanged() }
            }
            snapshot()
        } else if !enabled, let timer {
            timer.invalidate()
            self.timer = nil
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }
    }

    package var monitorsDescription: String {
        L("%lld монитор", NSScreen.visibleToUser.count)
    }

    package static func currentSignature() -> String {
        WindowLayoutRules.signature(NSScreen.visibleToUser.compactMap { screen in
            guard let id = screen.displayID else { return nil }
            let size = CGDisplayBounds(id).size
            return "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))-\(Int(size.width))x\(Int(size.height))"
        })
    }

    private func screensChanged() {
        quietUntil = Date().addingTimeInterval(6)
        let signature = Self.currentSignature()
        guard signature != currentSignature else { return }
        currentSignature = signature
        // Даём системе закончить перестановку, потом ставим окна на свои места.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            MainActor.assumeIsolated { WindowMemory.shared.restore() }
        }
    }

    /// Запомнить, где сейчас окна (для текущего набора мониторов).
    package func snapshot(force: Bool = false) {
        guard force || (restoring == 0 && Date() > quietUntil) else { return }
        guard !collecting else {
            if force { forcedAgain = true }
            return
        }
        collecting = true
        let signature = Self.currentSignature(), started = Date(), forgotten = self.forgotten
        let apps = Self.apps(), collect = collect
        queue.async { [weak self] in
            let windows = collect(apps)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.collecting = false
                    defer {
                        if self.forcedAgain {
                            self.forcedAgain = false
                            self.snapshot(force: true)
                        }
                    }
                    // Пока собирали, мониторы сменились — рамки уже не от того набора.
                    guard signature == Self.currentSignature(), forgotten == self.forgotten,
                          force || (self.restoring == 0 && started > self.quietUntil) else { return }
                    self.store(windows, signature: signature)
                }
            }
        }
    }

    private func store(_ windows: [WindowRef], signature: String) {
        // Окно на своём виртуальном дисплее или убранное мини-окном за край (видно не больше 3 pt) стоит там временно: такое место запоминать нельзя.
        let screens = VirtualDisplay.active().filter { !VirtualDisplay.isOwn($0) }.map(CGDisplayBounds)
        let windows = windows.filter { window in screens.contains { $0.intersection(window.frame).width > 3 } }
        let frames = Dictionary(windows.map { ($0.key, Frame($0.frame)) }, uniquingKeysWith: { $1 })
        guard !frames.isEmpty else { return }
        // Окна закрытых программ не забываем — вдруг их откроют снова.
        let before = layouts[signature]
        layouts[signature, default: [:]].merge(frames) { $1 }
        // Окна не двигались — файл не переписываем (снимок раз в 20 с).
        guard layouts[signature] != before else { return }
        save()
    }

    /// Расставить окна так, как они стояли при этом наборе мониторов.
    package func restore() {
        guard let saved = layouts[Self.currentSignature()] else { return }
        let apps = Self.apps(), collect = collect
        restoring += 1
        queue.async { [weak self] in
            var moved = 0
            for window in collect(apps) {
                guard let target = saved[window.key]?.rect, window.frame != target else { continue }
                if let element = window.element { WindowTiler.setFrame(target, of: element) }
                moved += 1
            }
            let count = moved
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.lastRestored = count
                    self.restoring -= 1
                    self.quietUntil = max(self.quietUntil, Date().addingTimeInterval(3))
                }
            }
        }
    }

    package func forget() {
        forgotten += 1
        layouts.removeAll()
        save()
    }

    private func save() {
        let layouts = layouts, file = file
        queue.async {
            if let data = try? JSONEncoder().encode(layouts) { try? data.write(to: file, options: .atomic) }
        }
    }

    private static func apps() -> [AppRef] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isHidden, app.processIdentifier != ownPID, let id = app.bundleIdentifier else { return nil }
            return AppRef(bundleID: id, pid: app.processIdentifier)
        }
    }

    /// Обычные окна программ с ключами и рамками. Программа не отвечает — её окна пропускаем целиком: ждать тайм-аут на
    /// каждом её окне незачем, в следующий раз ответит.
    private nonisolated static func windows(of apps: [AppRef]) -> [WindowRef] {
        apps.flatMap { app -> [WindowRef] in
            let element = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(element, 0.2)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
                  let windows = value as? [AXUIElement] else { return [] }
            var found: [(title: String, frame: CGRect, window: AXUIElement)] = []
            for window in windows {
                // Тайм-аут программы на её окна не распространяется.
                AXUIElementSetMessagingTimeout(window, 0.2)
                var subrole: CFTypeRef?, minimized: CFTypeRef?, title: CFTypeRef?
                if AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subrole) == .cannotComplete { return [] }
                guard (subrole as? String) == kAXStandardWindowSubrole as String else { continue }
                AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized)
                guard (minimized as? Bool) != true else { continue }
                if AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .cannotComplete { return [] }
                guard let frame = WindowTiler.frame(of: window) else { continue }
                found.append((title as? String ?? "", frame, window))
            }
            return zip(WindowLayoutRules.keys(bundleID: app.bundleID, titles: found.map(\.title)), found)
                .map { WindowRef(key: $0, frame: $1.frame, element: $1.window) }
        }
    }
}
