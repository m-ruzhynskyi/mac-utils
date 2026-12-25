import AppKit
import MUCore

/// Монитор в списке «Где показывать»: имя для человека и UUID, по которому хранится место панели. UUID не меняется после
/// отключения и перезагрузки, номер дисплея — меняется (D5).
package struct DockDisplayChoice: Equatable, Identifiable, Sendable {
    package let id: String
    package let name: String
    package let isMain: Bool
    package let size: CGSize

    package init(id: String, name: String, isMain: Bool, size: CGSize) {
        self.id = id; self.name = name; self.isMain = isMain; self.size = size
    }

    /// Одинаковые мониторы — с номером слева направо. `screens`: `x` — левый край, первый экран — основной.
    package static func list(_ screens: [(uuid: String, name: String, x: CGFloat, size: CGSize)]) -> [DockDisplayChoice] {
        let ordered = screens.enumerated().sorted { ($0.element.x, $0.offset) < ($1.element.x, $1.offset) }
        var seen: [String: Int] = [:]
        return ordered.map { index, screen in
            let count = screens.filter { $0.name == screen.name }.count
            seen[screen.name, default: 0] += 1
            return DockDisplayChoice(id: screen.uuid, name: count > 1 ? "\(screen.name) (\(seen[screen.name] ?? 1))" : screen.name,
                                     isMain: index == 0, size: screen.size)
        }
    }
}

extension DockController {
    /// Подключённые мониторы слева направо; дисплея «Скрытого экрана» среди них нет — панели на нём не бывает (D9).
    package var displayChoices: [DockDisplayChoice] {
        DockDisplayChoice.list(NSScreen.screens.compactMap { screen in
            guard let id = screen.displayID, !environment.isHiddenDisplay(id) else { return nil }
            return (Self.uuid(of: id), screen.localizedName, screen.frame.minX, screen.frame.size)
        })
    }
}
