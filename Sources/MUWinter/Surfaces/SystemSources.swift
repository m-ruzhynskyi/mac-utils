import AppKit
import ApplicationServices
import CoreGraphics
import IOKit.ps

/// Окна из CGWindowListCopyWindowInfo: только номер, процесс, рамка, слой, прозрачность и признак «скрыто от захвата».
/// Заголовки и содержимое не читаются — разрешение «Запись экрана» не нужно.
package final class CGWindowSource: WinterWindowSource {
    private var bundles: [Int32: String] = [:]

    package init() {}

    package func windows() -> [WinterWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var out: [WinterWindow] = []
        out.reserveCapacity(list.count)
        for info in list {
            guard let id = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let b = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: b) else { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
            let sharing = info[kCGWindowSharingState as String] as? Int ?? 1
            out.append(WinterWindow(id: id, pid: pid, bundleID: bundleID(pid), frame: rect, layer: layer, alpha: alpha,
                                    hiddenFromCapture: sharing == 0))
        }
        return out
    }

    private func bundleID(_ pid: Int32) -> String? {
        if let b = bundles[pid] { return b }
        let b = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        if bundles.count > 400 { bundles.removeAll() }
        bundles[pid] = b
        return b.isEmpty ? nil : b
    }
}

/// Док: рамка панели значков через Accessibility (разрешение у Mac Utils уже есть; без него рамки нет — и сугроба на Доке нет),
/// край и автоскрытие — из настроек Дока (только чтение). Запросов разрешений нет.
package final class AXDockSource: WinterDockSource {
    private var cached: (info: WinterDockInfo, at: Date)?

    package init() {}

    package func dock() -> WinterDockInfo {
        if let c = cached, Date().timeIntervalSince(c.at) < 2 { return c.info }
        let info = read()
        cached = (info, Date())
        return info
    }

    private func read() -> WinterDockInfo {
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        let autohide = (CFPreferencesCopyAppValue("autohide" as CFString, "com.apple.dock" as CFString) as? Bool) ?? false
        let orientation = (CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString) as? String) ?? "bottom"
        let edge = DockEdge(rawValue: orientation) ?? .bottom
        return WinterDockInfo(frame: edge == .bottom && !autohide ? iconListFrame() : nil, edge: edge, autohide: autohide)
    }

    private func iconListFrame() -> CGRect? {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &children) == .success,
              let items = children as? [AXUIElement] else { return nil }
        for item in items {
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(item, kAXRoleAttribute as CFString, &role)
            guard (role as? String) == (kAXListRole as String) else { continue }
            var pos: CFTypeRef?, size: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &pos) == .success,
                  AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &size) == .success,
                  let pv = pos, let sv = size,
                  // Тип CF проверяется по идентификатору: «as? AXValue» для CF-типов всегда «успешен».
                  CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { continue }
            var p = CGPoint.zero, s = CGSize.zero
            guard AXValueGetValue(unsafeDowncast(pv, to: AXValue.self), .cgPoint, &p),
                  AXValueGetValue(unsafeDowncast(sv, to: AXValue.self), .cgSize, &s) else { continue }
            return CGRect(origin: p, size: s)
        }
        return nil
    }
}

/// Питание: от батареи ли Mac.
package enum WinterPower {
    package static var onBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPMBatteryPowerKey
    }
}
