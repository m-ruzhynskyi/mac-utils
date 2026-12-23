import CoreGraphics
import Foundation

/// Где панель на экране.
package enum DockPlacement: String, Codable, CaseIterable, Sendable {
    case left, bottom, right, none
    package var isVertical: Bool { self == .left || self == .right }
}

package enum DockIconSize: String, Codable, CaseIterable, Sendable {
    case small, medium, large
    package var points: CGFloat {
        switch self {
        case .small: return 36
        case .medium: return 44
        case .large: return 56
        }
    }
}

/// Space по постоянным меткам, а не по номеру (P1). `uuid` бывает пустым: это отдельное значение на своём экране.
package struct DockSpaceKey: Codable, Hashable, Sendable {
    package let uuid: String
    package let display: String
    package init(uuid: String, display: String) { self.uuid = uuid; self.display = display }
}

/// Закреплённая программа: везде или в одном Space.
package struct DockPin: Codable, Equatable, Sendable {
    package let bundleID: String
    /// nil — во всех Space.
    package var space: DockSpaceKey?
    /// С какого времени Space не видно (P2): через 30 дней закрепление удаляется.
    package var missingSince: Date?

    package init(bundleID: String, space: DockSpaceKey? = nil, missingSince: Date? = nil) {
        self.bundleID = bundleID; self.space = space; self.missingSince = missingSince
    }
}

/// Настройки Dock. Незнакомое или повреждённое поле не роняет остальные: берётся значение по умолчанию.
package struct DockSettings: Codable, Equatable, Sendable {
    package static let finder = "com.apple.finder"
    package static let keepMissing: TimeInterval = 30 * 24 * 3600

    package var currentSpaceOnly = true
    package var perDisplay = true
    package var showsPins = true
    package var autoHide = false
    /// Превью окон при наведении (A2).
    package var hoverPreview = true
    /// Системная корзина в конце панели (T1).
    package var showsTrash = true
    /// Прятать системный Dock (K1): только после согласия.
    package var hidesSystemDock = false
    package var iconSize = DockIconSize.medium
    /// По UUID экрана (D5); нет записи — снизу.
    package var placements: [String: DockPlacement] = [:]
    package var pins = [DockPin(bundleID: DockSettings.finder)]

    package init() {}

    package init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? box.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        let base = DockSettings()
        currentSpaceOnly = read(.currentSpaceOnly, base.currentSpaceOnly)
        perDisplay = read(.perDisplay, base.perDisplay)
        showsPins = read(.showsPins, base.showsPins)
        autoHide = read(.autoHide, base.autoHide)
        hoverPreview = read(.hoverPreview, base.hoverPreview)
        showsTrash = read(.showsTrash, base.showsTrash)
        hidesSystemDock = read(.hidesSystemDock, base.hidesSystemDock)
        iconSize = read(.iconSize, base.iconSize)
        placements = read(.placements, base.placements)
        pins = read(.pins, base.pins)
    }

    package func placement(_ display: String) -> DockPlacement { placements[display] ?? .bottom }

    /// Закрепить: «везде» заменяет закрепления в отдельных Space, повторное ничего не меняет.
    package mutating func pin(_ bundleID: String, in space: DockSpaceKey?) {
        guard !pins.contains(where: { $0.bundleID == bundleID && ($0.space == nil || $0.space == space) }) else { return }
        if space == nil { pins.removeAll { $0.bundleID == bundleID } }
        pins.append(DockPin(bundleID: bundleID, space: space))
    }

    /// Открепить там, где кликнули: общее закрепление и закрепление этого Space, другие Space остаются.
    package mutating func unpin(_ bundleID: String, in space: DockSpaceKey?) {
        pins.removeAll { $0.bundleID == bundleID && ($0.space == nil || $0.space == space) }
    }

    /// Переставить закрепление рядом с соседями по панели: общий список один, поэтому порядок одинаков на всех экранах.
    /// Закрепления других Space между соседями остаются на своих местах.
    package mutating func movePin(_ bundleID: String, after: String?, before: String?, in space: DockSpaceKey?) {
        let moved = pins.filter { $0.bundleID == bundleID }
        var rest = pins.filter { $0.bundleID != bundleID }
        func isHere(_ pin: DockPin) -> Bool { pin.space == nil || space == nil || pin.space == space }
        let index = before.flatMap { id in rest.firstIndex { $0.bundleID == id && isHere($0) } }
            ?? after.flatMap { id in rest.firstIndex { $0.bundleID == id && isHere($0) }.map { $0 + 1 } }
        guard !moved.isEmpty, let index else { return }
        rest.insert(contentsOf: moved, at: index)
        pins = rest
    }

    /// Закреплённые для панели; Finder первый. `space` nil — Space неизвестен (S2): закрепления отдельных Space видны везде.
    package func pinned(in space: DockSpaceKey?) -> [String] {
        guard showsPins else { return [] }
        var ids: [String] = []
        for pin in pins where (pin.space == nil || space == nil || pin.space == space) && !ids.contains(pin.bundleID) { ids.append(pin.bundleID) }
        return ids.filter { $0 == Self.finder } + ids.filter { $0 != Self.finder }
    }

    /// Space закреплений, которых сейчас нет. Экран отключён — это не удаление Space (D5): `displays` — подключённые.
    package mutating func expire(spaces: Set<DockSpaceKey>, displays: Set<String>, now: Date) {
        guard !spaces.isEmpty else { return }
        for index in pins.indices {
            guard let space = pins[index].space, displays.contains(space.display) else { continue }
            if spaces.contains(space) { pins[index].missingSince = nil } else if pins[index].missingSince == nil { pins[index].missingSince = now }
        }
        pins.removeAll { $0.missingSince.map { now.timeIntervalSince($0) > Self.keepMissing } ?? false }
    }
}

/// Хранение настроек одной записью JSON.
package struct DockSettingsStore {
    package static let key = "dockSettings"
    private let defaults: UserDefaults
    package init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    package func load() -> DockSettings {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(DockSettings.self, from: $0) } ?? DockSettings()
    }

    package func save(_ settings: DockSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
