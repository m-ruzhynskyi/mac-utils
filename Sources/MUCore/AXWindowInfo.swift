import ApplicationServices
import CoreGraphics

/// Окно приложения по данным Accessibility.
package struct AXWindowInfo {
    package let element: AXUIElement
    package let windowID: CGWindowID?
    package let title: String
    package let frame: CGRect
    package let isMinimized: Bool
    /// Показывать в переключателе (`isSwitchable`).
    package let isStandard: Bool

    /// nil — приложение не ответило по AX (тогда окна проверяются только по CG).
    package static func windows(pid: pid_t) -> [AXWindowInfo]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let elements = value as? [AXUIElement] else { return nil }
        let displays = displayBounds()
        return elements.map { AXWindowInfo($0, displays: displays) }
    }

    /// Окно для переключателя: обычное или диалог, а ещё окно без рамки на весь экран (стрим, игра) — ему macOS даёт
    /// `AXUnknown`. Без заголовка или меньше экрана такое окно — оверлей или служебное, в список не идёт.
    package static func isSwitchable(role: String?, subrole: String?, title: String, frame: CGRect, displays: [CGRect]) -> Bool {
        guard role == kAXWindowRole as String else { return false }
        switch subrole {
        case kAXStandardWindowSubrole as String, kAXDialogSubrole as String: return true
        case nil, kAXUnknownSubrole as String: return !title.isEmpty && displays.contains { covers(frame, display: $0) }
        default: return false
        }
    }

    /// Весь экран или всё ниже выреза камеры (координаты CG: начало — вверху слева).
    package static func covers(_ frame: CGRect, display: CGRect) -> Bool {
        abs(frame.minX - display.minX) <= 1 && abs(frame.maxX - display.maxX) <= 1 && abs(frame.maxY - display.maxY) <= 1
            && frame.minY >= display.minY - 1 && frame.minY <= display.minY + notchLimit
    }
    private static let notchLimit: CGFloat = 50

    private static func displayBounds() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }

    package init(_ element: AXUIElement, displays: [CGRect]) {
        self.element = element
        // Таймаут задаём на самом окне: наследуют ли его дочерние элементы приложения, не гарантировано.
        AXUIElementSetMessagingTimeout(element, 0.15)
        windowID = AXWindowID.of(element)
        title = Self.string(element, kAXTitleAttribute) ?? ""
        isMinimized = Self.bool(element, kAXMinimizedAttribute) ?? false
        let role = Self.string(element, kAXRoleAttribute)
        let subrole = Self.string(element, kAXSubroleAttribute)
        var origin = CGPoint.zero, size = CGSize.zero
        if let position = Self.value(element, kAXPositionAttribute) { AXValueGetValue(position, .cgPoint, &origin) }
        if let sizeValue = Self.value(element, kAXSizeAttribute) { AXValueGetValue(sizeValue, .cgSize, &size) }
        frame = CGRect(origin: origin, size: size)
        isStandard = Self.isSwitchable(role: role, subrole: subrole, title: title, frame: frame, displays: displays)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }

    private static func bool(_ element: AXUIElement, _ name: String) -> Bool? {
        attribute(element, name) as? Bool
    }

    private static func value(_ element: AXUIElement, _ name: String) -> AXValue? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }
}
