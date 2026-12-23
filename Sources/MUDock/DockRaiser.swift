import AppKit
import ApplicationServices
import MUCore

/// Поднимает одно окно и даёт ему фокус. Окна той же программы на других экранах остаются на месте (A9): нужное окно
/// сначала становится главным, и только потом вперёд выходит программа — `WindowActivation` переключателя делает наоборот.
/// `kAXFrontmost` не трогаем: он активирует программу целиком, и на другом экране всплывало её второе окно (22.12, Safari).
@MainActor
enum DockRaiser {
    enum Result: String { case raised, notFront, cancelled, notFound, noAnswer, suppressed }

    /// `mayPost` — можно ли послать окну событие, если программа не отдаёт ему фокус сама.
    static func raise(_ id: CGWindowID, pid: pid_t, mayPost: Bool) async -> Result {
        guard ScreenOutput.mayShow("Dock: переход к окну") else { return .suppressed }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return .notFound }
        // Сразу, не дожидаясь ответа Accessibility: спрятанное кликом так же быстро возвращается.
        if app.isHidden { app.unhide() }
        let before = CGWindowEntry.onScreen()
        let frame = before.first { $0.id == id }?.frame
        let found = await DockAX.run { find(id, pid: pid, frame: frame) }
        guard !Task.isCancelled else { return .cancelled }
        guard case .success(let window) = found else { return found == .noAnswer ? .noAnswer : .notFound }
        await DockAX.run {
            let element = window.value
            var minimized: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minimized) == .success, minimized as? Bool == true {
                AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
        }
        let steps = DockRaise(
            main: { await DockAX.run { focus(window.value) } },
            bring: { FrontProcess.bring(pid, window: id) },
            activate: { app.activate(options: []) },
            isFront: { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid },
            focus: {
                guard let focused = await DockAX.run({ focusedWindow(pid) }) else { return .unknown }
                return focused == id ? .target : .other
            },
            isButtonDown: { CGEventSource.buttonState(.combinedSessionState, button: .left) },
            postKey: { FrontProcess.makeKey(pid, window: id) },
            mayPost: mayPost,
            pause: { try? await Task.sleep(nanoseconds: $0 * 1_000_000) })
        let outcome = await steps.run()
        guard !outcome.isCancelled else { return .cancelled }
        let after = CGWindowEntry.onScreen()
        // Всплыло ли соседнее окно. Без имён и заголовков.
        let extra = DockOrder.moved(pid: pid, except: id, before: before, after: after)
        let isFirst = after.first { $0.pid == pid }?.id == id
        Log.window.info("Dock: окно поднято (\(outcome.way, privacy: .public)), программа впереди: \(outcome.isFront), окно первое: \(isFirst), фокус: \(outcome.focus, privacy: .public), лишних окон по шагам: \(extra)")
        return outcome.isFront ? .raised : .notFront
    }

    /// Свернуть одно окно; false — программа не отвечает или не даёт (полный экран, окно без кнопки).
    static func minimize(_ id: CGWindowID, pid: pid_t) async -> Bool {
        guard ScreenOutput.mayShow("Dock: свернуть окно") else { return false }
        let frame = CGWindowEntry.onScreen().first { $0.id == id }?.frame
        return await DockAX.run {
            guard case .success(let window) = find(id, pid: pid, frame: frame) else { return false }
            return AXUIElementSetAttributeValue(window.value, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
        }
    }

    /// Окно, которое сама программа считает активным.
    private nonisolated static func focusedWindow(_ pid: pid_t) -> CGWindowID? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AXWindowID.of(value as! AXUIElement)
    }

    private enum Found: Equatable {
        case success(UncheckedSendable<AXUIElement>), notFound, noAnswer
        static func == (a: Found, b: Found) -> Bool {
            switch (a, b) {
            case (.notFound, .notFound), (.noAnswer, .noAnswer): return true
            default: return false
            }
        }
    }

    private nonisolated static func find(_ id: CGWindowID, pid: pid_t, frame: CGRect?) -> Found {
        guard let windows = AXWindowInfo.windows(pid: pid) else { return .noAnswer }
        guard let index = DockWindowMatch.index(of: id, frame: frame, in: windows.map { ($0.windowID, $0.frame) }) else { return .notFound }
        return .success(UncheckedSendable(windows[index].element))
    }

    private nonisolated static func focus(_ window: AXUIElement) {
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }
}

/// Запись события оконного сервера. Раскладка закрытая: поля и точка вне содержимого — как в AltTab (`WindowFocusEvent`),
/// сверено с исходником 22.12. У yabai те же поля, но точка задана иначе.
package enum DockKeyEvent {
    /// Объявленная длина — 0xF8, но сервер может читать дальше: хвост выделен и обнулён.
    static let length = 0xF8, allocated = 0x100
    /// Заведомо вне любого окна и экрана.
    static let point = CGPoint(x: 300_000, y: 300_000)

    /// «Нажато» и «отпущено» для одного окна.
    package static func records(window: CGWindowID) -> [[UInt8]] {
        [UInt8(1), 2].map { type in
            var bytes = [UInt8](repeating: 0, count: allocated)
            bytes.withUnsafeMutableBytes { raw in
                raw[0x04] = UInt8(length)
                raw[0x08] = type
                raw[0x3A] = 0x10
                raw.storeBytes(of: point, toByteOffset: 0x10, as: CGPoint.self)
                raw.storeBytes(of: point, toByteOffset: 0x20, as: CGPoint.self)
                raw.storeBytes(of: window, toByteOffset: 0x3C, as: CGWindowID.self)
            }
            return bytes
        }
    }
}

/// Проверка A9 для журнала: сколько других окон программы обогнало окна чужих программ.
package enum DockOrder {
    package static func moved(pid: pid_t, except id: CGWindowID, before: [CGWindowEntry], after: [CGWindowEntry]) -> Int {
        func behind(_ window: CGWindowID, _ list: [CGWindowEntry]) -> Set<CGWindowID>? {
            guard let index = list.firstIndex(where: { $0.id == window }) else { return nil }
            return Set(list[index...].filter { $0.pid != pid }.map(\.id))
        }
        return before.filter { $0.pid == pid && $0.id != id }.filter { window in
            guard let old = behind(window.id, before), let new = behind(window.id, after) else { return false }
            return !new.isSubset(of: old)
        }.count
    }
}

/// Вывести вперёд программу с одним её окном: `_SLPSSetFrontProcessWithOptions` с номером окна (SkyLight, закрытая; так же
/// делает `Activator` «Скрытого экрана»). Обычная активация из фоновой программы на macOS 14+ срабатывает не всегда.
private enum FrontProcess {
    private typealias SetFront = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32) -> Int32
    private typealias GetProcess = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32

    private static let setFront: SetFront? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let symbol = dlsym(handle, "_SLPSSetFrontProcessWithOptions") else { return nil }
        return unsafeBitCast(symbol, to: SetFront.self)
    }()
    private static let getProcess: GetProcess? = {
        guard let handle = dlopen(nil, RTLD_NOW), let symbol = dlsym(handle, "GetProcessForPID") else { return nil }
        return unsafeBitCast(symbol, to: GetProcess.self)
    }()
    private typealias PostEvent = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32
    private static let postEvent: PostEvent? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let symbol = dlsym(handle, "SLPSPostEventRecordTo") else { return nil }
        return unsafeBitCast(symbol, to: PostEvent.self)
    }()
    private static let userGenerated: UInt32 = 0x200

    /// Сделать окно активным: пара событий «нажато/отпущено» вне содержимого — программа меняет активное окно, а нажимать нечего.
    static func makeKey(_ pid: pid_t, window: CGWindowID) -> Bool {
        guard let postEvent, let getProcess else { return false }
        var psn = ProcessSerialNumber()
        return withUnsafeMutableBytes(of: &psn) { target in
            guard getProcess(pid, target.baseAddress!) == 0 else { return false }
            return DockKeyEvent.records(window: window).allSatisfy { record in
                var record = record
                return record.withUnsafeMutableBytes { postEvent(target.baseAddress!, $0.baseAddress!) } == 0
            }
        }
    }

    static func bring(_ pid: pid_t, window: CGWindowID) -> Bool {
        guard let setFront, let getProcess else { return false }
        var psn = ProcessSerialNumber()
        return withUnsafeMutableBytes(of: &psn) { raw in
            getProcess(pid, raw.baseAddress!) == 0 && setFront(raw.baseAddress!, window, userGenerated) == 0
        }
    }
}
