import CoreGraphics
import Foundation

/// Запись `CGWindowListCopyWindowInfo` про обычное видимое окно: нулевой слой, непрозрачное, не слишком маленькое.
package struct CGWindowEntry: Equatable, Sendable {
    package let id: CGWindowID
    package let pid: pid_t
    /// Координаты CG: начало — вверху слева главного экрана.
    package let frame: CGRect
    /// Пустой без «Записи экрана».
    package let title: String

    /// Меньше — служебные окна.
    package static let minSize = CGSize(width: 100, height: 60)

    /// nil — не обычное окно (панель, меню, прозрачное, слишком маленькое).
    package init?(info: [String: Any]) {
        guard (info[kCGWindowLayer as String] as? Int) == 0,
              ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0,
              let pid = info[kCGWindowOwnerPID as String] as? Int32,
              let number = info[kCGWindowNumber as String] as? UInt32,
              let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
              bounds.width >= Self.minSize.width, bounds.height >= Self.minSize.height else { return nil }
        id = number
        self.pid = pid
        frame = bounds
        title = info[kCGWindowName as String] as? String ?? ""
    }

    /// Обычные окна видимых Space всех экранов, спереди назад. Быстро (около 1 мс), без Accessibility.
    package static func onScreen() -> [CGWindowEntry] { list([.optionOnScreenOnly, .excludeDesktopElements]) }

    /// Записи всех Space. Здесь много служебных и давно закрытых окон — что из этого настоящее, решает вызывающий.
    package static func all() -> [CGWindowEntry] { list([.optionAll, .excludeDesktopElements]) }

    /// Записи этих окон одним запросом: и свёрнутых, и скрытых. Закрытых в ответе нет.
    package static func described(_ ids: [CGWindowID]) -> [CGWindowEntry] {
        guard !ids.isEmpty else { return [] }
        var values = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let array = CFArrayCreate(nil, &values, values.count, nil) else { return [] }
        return (CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] ?? []).compactMap(CGWindowEntry.init(info:))
    }

    /// Заголовки этих окон; без «Записи экрана» — пустые.
    package static func titles(_ ids: [CGWindowID]) -> [CGWindowID: String] {
        Dictionary(described(ids).map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }

    private static func list(_ options: CGWindowListOption) -> [CGWindowEntry] {
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap(CGWindowEntry.init(info:))
    }
}
