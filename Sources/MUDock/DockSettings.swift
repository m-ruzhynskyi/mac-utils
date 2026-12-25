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

/// Где закрепить или открепить.
package enum DockPinScope: Equatable, Sendable { case everywhere, display, space }

/// Какая это панель: монитор по UUID и Space. nil — неизвестно или панель одна на все мониторы: подходит любое закрепление.
package struct DockPlace: Equatable, Sendable {
    package var display: String?
    package var space: DockSpaceKey?
    package init(display: String? = nil, space: DockSpaceKey? = nil) { self.display = display; self.space = space }
}

/// Как программа закреплена на этой панели — для галочек меню.
package struct DockPinInfo: Equatable, Sendable {
    package let scope: DockPinScope
    /// Закреплена ещё где-то: есть что открепить и там.
    package let hasOthers: Bool
    package init(scope: DockPinScope, hasOthers: Bool = false) { self.scope = scope; self.hasOthers = hasOthers }
}

/// Закреплённая программа: на всех мониторах (кроме `except`), на одном мониторе или в одном Space. Записи прежних версий —
/// без `display` и `except` — читаются как «на всех».
package struct DockPin: Codable, Equatable, Sendable {
    package let bundleID: String
    /// nil — не привязана к Space.
    package var space: DockSpaceKey?
    /// UUID монитора; nil — не привязана к монитору.
    package var display: String?
    /// Мониторы, на которых «закреплённую на всех» открепили. Новый монитор закрепление получит.
    package var except: [String]?
    /// С какого времени Space не видно (P2): через 30 дней закрепление удаляется.
    package var missingSince: Date?

    package init(bundleID: String, space: DockSpaceKey? = nil, display: String? = nil, except: [String]? = nil, missingSince: Date? = nil) {
        self.bundleID = bundleID; self.space = space; self.display = display; self.except = except; self.missingSince = missingSince
    }

    var isEverywhere: Bool { space == nil && display == nil }

    func isVisible(at place: DockPlace) -> Bool {
        if let space { return place.space == nil || space == place.space }
        guard let here = place.display else { return true }
        return display.map { $0 == here } ?? !(except ?? []).contains(here)
    }

    func adding(except id: String) -> DockPin { with(except: (except ?? []).filter { $0 != id } + [id]) }
    func removing(except id: String) -> DockPin { with(except: (except ?? []).filter { $0 != id }) }
    private func with(except list: [String]) -> DockPin {
        var pin = self
        pin.except = list.isEmpty ? nil : list
        return pin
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
    /// Программы, чей значок не показываем ни на одной панели: сами программы работают как работали. Закрепления остаются —
    /// вернули значок, и он на прежнем месте.
    package private(set) var hiddenApps: [String] = []

    /// Плитка «Фоновые» в конце панели: запущенные программы без окон.
    package var showsBackground = false
    /// Через сколько дней предлагать закрыть; 0 — не предлагать.
    package var backgroundDays = 7
    package static let backgroundDaysChoices = [3, 7, 30, 0]
    /// Про эти программы не предлагаем.
    package private(set) var backgroundKept: [String] = []

    /// Зрители трансляции Mac Utils видят панель со значками.
    package var showsOnStream = false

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
        // Повреждённая или незнакомая запись теряется одна, соседние остаются.
        placements = read(.placements, [String: Lossy<DockPlacement>]()).compactMapValues(\.value)
        pins = (try? box.decodeIfPresent([Lossy<DockPin>].self, forKey: .pins)).flatMap { $0 }?.compactMap(\.value) ?? base.pins
        hiddenApps = read(.hiddenApps, [Lossy<String>]()).compactMap(\.value)
        showsOnStream = read(.showsOnStream, base.showsOnStream)
        showsBackground = read(.showsBackground, base.showsBackground)
        let days = read(.backgroundDays, base.backgroundDays)
        backgroundDays = Self.backgroundDaysChoices.contains(days) ? days : base.backgroundDays
        backgroundKept = read(.backgroundKept, [Lossy<String>]()).compactMap(\.value)
    }

    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    package func isHidden(_ bundleID: String?) -> Bool { bundleID.map(hiddenApps.contains) ?? false }

    package mutating func setHidden(_ isHidden: Bool, _ bundleID: String) {
        hiddenApps.removeAll { $0 == bundleID }
        if isHidden { hiddenApps.append(bundleID) }
    }

    package mutating func setKept(_ isKept: Bool, _ bundleID: String) {
        backgroundKept.removeAll { $0 == bundleID }
        if isKept { backgroundKept.append(bundleID) }
    }

    package func placement(_ display: String) -> DockPlacement { placements[display] ?? .bottom }

    /// Закрепить. Пункты меню — как выбор одного: «на этом мониторе» у закреплённой на всех оставляет её только здесь.
    /// Закрепление на других мониторах, сделанное отдельно, не трогаем. Место в порядке сохраняется.
    package mutating func pin(_ bundleID: String, _ scope: DockPinScope, at place: DockPlace) {
        let mine = pins.filter { $0.bundleID == bundleID }
        let common = mine.first(where: \.isEverywhere)
        switch scope {
        case .everywhere:
            replace(bundleID, with: [DockPin(bundleID: bundleID)])
        case .display:
            guard let here = place.display else { return }
            // Закрепления в Space этого монитора в новое уже входят.
            let rest = mine.filter { $0.space == nil || $0.space?.display != here && $0.space != place.space }
            if let common {
                if !common.isVisible(at: place) {
                    replace(bundleID, with: rest.map { $0.isEverywhere ? $0.removing(except: here) : $0 })
                } else if common.except == nil {
                    replace(bundleID, with: [DockPin(bundleID: bundleID, display: here)])
                }
            } else if !mine.contains(where: { $0.display == here }) {
                replace(bundleID, with: rest + [DockPin(bundleID: bundleID, display: here)])
            }
        case .space:
            guard let space = place.space else { return }
            let rest = mine.compactMap { pin -> DockPin? in
                if pin.isEverywhere, pin.isVisible(at: place) { return pin.except == nil ? nil : place.display.map(pin.adding) }
                return pin.space == space || pin.display != nil && pin.display == place.display ? nil : pin
            }
            replace(bundleID, with: rest + [DockPin(bundleID: bundleID, space: space)])
        }
    }

    /// Открепить: на всех мониторах, только на этом или в этом Space. Остальные места остаются.
    package mutating func unpin(_ bundleID: String, _ scope: DockPinScope, at place: DockPlace) {
        let mine = pins.filter { $0.bundleID == bundleID }
        switch scope {
        case .everywhere: replace(bundleID, with: [])
        case .display:
            guard let here = place.display else { return replace(bundleID, with: []) }
            replace(bundleID, with: mine.compactMap { pin in
                if pin.isEverywhere { return pin.adding(except: here) }
                return pin.display == here || pin.space != nil && (pin.space?.display == here || pin.space == place.space) ? nil : pin
            })
        case .space:
            replace(bundleID, with: mine.filter { $0.space == nil || place.space != nil && $0.space != place.space })
        }
    }

    /// Как закреплена здесь; nil — на этой панели не закреплена.
    package func pinInfo(_ bundleID: String, at place: DockPlace) -> DockPinInfo? {
        let mine = pins.filter { $0.bundleID == bundleID }, here = mine.filter { $0.isVisible(at: place) }
        if let common = here.first(where: \.isEverywhere) {
            return common.except == nil ? DockPinInfo(scope: .everywhere) : DockPinInfo(scope: .display, hasOthers: true)
        }
        guard !here.isEmpty else { return nil }
        return DockPinInfo(scope: here.contains { $0.display != nil } ? .display : .space, hasOthers: mine.count > here.count)
    }

    private mutating func replace(_ bundleID: String, with new: [DockPin]) {
        let index = pins.firstIndex { $0.bundleID == bundleID } ?? pins.count
        pins.removeAll { $0.bundleID == bundleID }
        pins.insert(contentsOf: new, at: min(index, pins.count))
    }

    /// Переставить закрепление рядом с соседями по панели: общий список один, поэтому порядок одинаков на всех экранах.
    /// Закрепления других Space между соседями остаются на своих местах.
    package mutating func movePin(_ bundleID: String, after: String?, before: String?, at place: DockPlace) {
        let moved = pins.filter { $0.bundleID == bundleID }
        var rest = pins.filter { $0.bundleID != bundleID }
        let index = before.flatMap { id in rest.firstIndex { $0.bundleID == id && $0.isVisible(at: place) } }
            ?? after.flatMap { id in rest.firstIndex { $0.bundleID == id && $0.isVisible(at: place) }.map { $0 + 1 } }
        guard !moved.isEmpty, let index else { return }
        rest.insert(contentsOf: moved, at: index)
        pins = rest
    }

    /// Закреплённые для панели; Finder первый. Space неизвестен (S2) — закрепления отдельных Space видны везде.
    package func pinned(at place: DockPlace) -> [String] {
        guard showsPins else { return [] }
        var ids: [String] = []
        for pin in pins where pin.isVisible(at: place) && !ids.contains(pin.bundleID) && !isHidden(pin.bundleID) { ids.append(pin.bundleID) }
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
