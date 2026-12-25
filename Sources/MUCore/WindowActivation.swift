import AppKit
import ApplicationServices

/// Надёжная активация выбранного окна из фонового процесса.
@MainActor
package enum WindowActivation {
    /// Какое окно поднять. `windowID` и `axWindow` nil — только программу.
    package struct Target {
        package let app: NSRunningApplication
        package let windowID: CGWindowID?
        package let axWindow: AXUIElement?
        package let title: String
        package let isMinimized: Bool

        package init(app: NSRunningApplication, windowID: CGWindowID?, axWindow: AXUIElement?, title: String, isMinimized: Bool) {
            self.app = app; self.windowID = windowID; self.axWindow = axWindow; self.title = title; self.isMinimized = isMinimized
        }
    }

    package static func activate(_ item: Target) {
        let app = item.app
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { return activateOwn(item) }
        if app.isHidden { app.unhide() }

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.3)
        let window = item.axWindow ?? findWindow(item, in: appElement)

        if let window {
            if item.isMinimized || (attribute(window, kAXMinimizedAttribute) as? Bool) == true {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            app.activate(options: [])
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        } else {
            app.activate(options: [])
            AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
    }

    /// Своё окно — средствами AppKit (AX к своему процессу не ходим): свёрнутое разворачивается.
    private static func activateOwn(_ item: Target) {
        if NSApp.isHidden { NSApp.unhide(nil) }
        ScreenOutput.activateApp(ignoringOtherApps: true)
        guard let number = item.windowID, let window = NSApp.window(withWindowNumber: Int(number)) else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFrontOnScreen()
    }

    /// Если AX-окно не сохранилось — ищем его по номеру, затем по заголовку.
    private static func findWindow(_ item: Target, in appElement: AXUIElement) -> AXUIElement? {
        guard let windows = attribute(appElement, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        if let id = item.windowID, let match = windows.first(where: { AXWindowID.of($0) == id }) {
            return match
        }
        return windows.first { (attribute($0, kAXTitleAttribute) as? String) == item.title }
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
}
