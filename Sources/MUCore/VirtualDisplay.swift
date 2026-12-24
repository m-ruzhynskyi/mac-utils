import AppKit
import CoreGraphics

/// Свои виртуальные дисплеи («Скрытый экран» и место для убранных окон). Человек их не видит: в списках мониторов, раскладках
/// окон и трансляции их быть не должно.
package enum VirtualDisplay {
    /// Производитель «MU» в описании дисплея.
    package static let vendorID: UInt32 = 0x4D55
    /// Модель: «HS» — «Скрытый экран», «HP» — окна, убранные мини-окном.
    package static let hiddenScreenModel: UInt32 = 0x4853
    package static let parkingModel: UInt32 = 0x4850

    package static func isOwn(_ id: CGDirectDisplayID) -> Bool { CGDisplayVendorNumber(id) == vendorID }
    package static func isParking(_ id: CGDirectDisplayID) -> Bool { isOwn(id) && CGDisplayModelNumber(id) == parkingModel }

    /// Активные дисплеи; первый — главный.
    package static func active() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// Рамки своих дисплеев (координаты CG).
    package static func frames() -> [CGRect] { active().filter(isOwn).map(CGDisplayBounds) }
}

extension NSScreen {
    /// Экраны, которые видит человек.
    package static var visibleToUser: [NSScreen] { screens.filter { $0.displayID.map { !VirtualDisplay.isOwn($0) } ?? true } }
}
