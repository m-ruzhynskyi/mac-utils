import CoreGraphics
import Foundation
import MUCore

/// Окно в панели: номер, программа, рамка (координаты CG — начало вверху слева главного экрана).
package struct DockWindow: Equatable, Sendable {
    package let id: CGWindowID
    package let pid: pid_t
    package let frame: CGRect
    /// Свёрнуто или программа скрыта (⌘H): на экране окна нет, но в панели оно остаётся (D4).
    package let isAway: Bool
    /// Окно в Space, которого сейчас не видно ни на одном экране.
    package let isElsewhere: Bool

    package init(id: CGWindowID, pid: pid_t, frame: CGRect, isAway: Bool = false, isElsewhere: Bool = false) {
        self.id = id; self.pid = pid; self.frame = frame; self.isAway = isAway; self.isElsewhere = isElsewhere
    }

    package init(_ entry: CGWindowEntry) { self.init(id: entry.id, pid: entry.pid, frame: entry.frame) }
}

/// Обычная программа (со значком в Dock).
package struct DockApp: Equatable, Sendable {
    package let pid: pid_t
    package let name: String
    package let bundleID: String?
    package let launched: Date?

    package init(pid: pid_t, name: String, bundleID: String? = nil, launched: Date? = nil) {
        self.pid = pid; self.name = name; self.bundleID = bundleID; self.launched = launched
    }
}

package struct DockDisplay: Equatable, Sendable {
    package let id: CGDirectDisplayID
    /// Координаты CG, как у окон.
    package let frame: CGRect
    /// UUID экрана: номер меняется, настройки хранятся по UUID (D5).
    package let uuid: String
    /// Видимый на нём Space и его номер; nil — закрытые функции недоступны (S2).
    package let space: DockSpaceKey?
    package let spaceNumber: Int?
    /// Видимый Space — программа на весь экран.
    package let isFullScreenSpace: Bool

    package init(id: CGDirectDisplayID, frame: CGRect, uuid: String = "", space: DockSpaceKey? = nil, spaceNumber: Int? = nil,
                 isFullScreenSpace: Bool = false) {
        self.isFullScreenSpace = isFullScreenSpace
        self.id = id; self.frame = frame; self.uuid = uuid; self.space = space; self.spaceNumber = spaceNumber
    }
}

package struct DockItem: Equatable, Identifiable, Sendable {
    /// nil — не запущена или показывать нечего (D10): снаружи это неотличимо.
    package let pid: pid_t?
    package let bundleID: String?
    package let name: String
    /// Окна программы в области этой панели: спереди назад, свёрнутые в конце. Их же показывает выбор (A7).
    package let windows: [CGWindowID]
    /// Последнее использованное окно вне этой панели — для закреплённой программы без окон здесь.
    package let outside: CGWindowID?
    /// Здесь окно, с которым сейчас работают.
    package let isActive: Bool
    package let isPinned: Bool
    /// Где закреплена — для меню.
    package var pin: DockPinInfo?
    /// Закреплена, но её окна на «Скрытом экране» (D10): клик ничего не делает.
    package let isConcealed: Bool
    /// Когда запущена: у программы без кода только так видно, что процесс всё тот же.
    package var launched: Date?
    package var id: String { isPinned ? "pin-\(bundleID ?? "")" : "pid-\(pid ?? 0)" }
    package var windowCount: Int { windows.count }

    package init(pid: pid_t?, bundleID: String? = nil, name: String, windows: [CGWindowID], outside: CGWindowID? = nil, isActive: Bool,
                 isPinned: Bool = false, isConcealed: Bool = false) {
        self.pid = pid; self.bundleID = bundleID; self.name = name; self.windows = windows; self.outside = outside
        self.isActive = isActive; self.isPinned = isPinned; self.isConcealed = isConcealed
    }
}

extension DockItem {
    /// Программа без окон — для значка и команд.
    init(_ app: DockApp) {
        self.init(pid: app.pid, bundleID: app.bundleID, name: app.name, windows: [], isActive: false)
        launched = app.launched
    }
}

/// Что делает клик по иконке (A1).
package enum DockClick: Equatable {
    /// Запустить или открыть программу. Конкретное окно без «Универсального доступа» не поднять: какое выйдет, решает macOS (S5).
    case openApp
    case raise(CGWindowID)
    /// Единственное окно здесь, и с ним уже работают: свернуть. Следующий клик вернёт его.
    case minimize(CGWindowID)
    case pick
    /// Окна программы на «Скрытом экране» (D10).
    case nothing

    package static func of(_ item: DockItem, canRaise: Bool) -> DockClick {
        if item.isConcealed { return .nothing }
        guard canRaise, item.pid != nil else { return .openApp }
        if let first = item.windows.first { return item.windows.count > 1 ? .pick : item.isActive ? .minimize(first) : .raise(first) }
        return item.outside.map(DockClick.raise) ?? .openApp
    }
}

/// Состав одной панели.
package struct DockPanelState: Equatable, Sendable {
    package let displayID: CGDirectDisplayID
    package var items: [DockItem]
    /// Весь экран занят одним окном (стрим, игра): панель спрятана.
    package let isCovered: Bool
    package let placement: DockPlacement
    package let iconSize: CGFloat
    package let space: DockSpaceKey?
    /// UUID монитора; nil — панель одна на все.
    package let displayUUID: String?
    package var place: DockPlace { DockPlace(display: displayUUID, space: space) }
    /// Номер Space в начале панели; только когда включены оба режима.
    package let spaceNumber: Int?
    /// Корзина в конце панели; nil — выключена.
    package let trash: DockTrashState?
    /// Место виджетов; состав о них не знает, ставит `DockController`.
    package var widgets = DockWidgetSpan.none
    /// Плитка «Фоновые» перед корзиной; nil — выключена.
    package var background: DockBackgroundTile?
    /// Мест после программ: плитка и корзина занимают их, как ещё одна иконка.
    package var tail: Int { (trash == nil ? 0 : 1) + (background == nil ? 0 : 1) }

    package init(displayID: CGDirectDisplayID, items: [DockItem], isCovered: Bool, placement: DockPlacement = .bottom,
                 iconSize: CGFloat = DockIconSize.medium.points, space: DockSpaceKey? = nil, spaceNumber: Int? = nil,
                 trash: DockTrashState? = nil, displayUUID: String? = nil) {
        self.trash = trash
        self.displayUUID = displayUUID
        self.displayID = displayID; self.items = items; self.isCovered = isCovered; self.placement = placement
        self.iconSize = iconSize; self.space = space; self.spaceNumber = spaceNumber
    }
}

/// Окна, программы и экраны → состав панелей. Без AppKit и системы: проверяется тестами.
package enum DockComposer {
    /// Экран, на котором лежит большая часть окна (D1); окно вне всех экранов — nil.
    package static func display(of frame: CGRect, in displays: [DockDisplay]) -> CGDirectDisplayID? {
        var best: (id: CGDirectDisplayID, area: CGFloat)?
        for display in displays {
            let part = frame.intersection(display.frame)
            guard !part.isNull else { continue }
            let area = part.width * part.height
            if area > (best?.area ?? 0) { best = (display.id, area) }
        }
        return best?.id
    }

    /// Состав панелей по режимам (раздел 3 ТЗ). Первый из `displays` — главный экран: на нём панель, если она одна на все.
    /// Сначала закреплённые, затем открытые здесь в порядке запуска (A4); окна — как в `windows` (спереди назад), потом
    /// окна невидимых Space, свёрнутые в конце.
    /// `hidden` — дисплей «Скрытого экрана»: панели на нём нет, окна с него не учитываются нигде (D9). Программа с окном
    /// на нём спрятана целиком, если выбрана в «Скрытом экране» или это неизвестно (`chosen` без записи).
    package static func panels(windows: [DockWindow], apps: [DockApp], displays: [DockDisplay], settings: DockSettings = DockSettings(),
                               hidden: Set<CGDirectDisplayID> = [], chosen: [pid_t: Bool] = [:], activeWindow: CGWindowID? = nil,
                               trash: DockTrashState? = nil, installed: (String) -> String? = { _ in nil }) -> [DockPanelState] {
        let known = Dictionary(apps.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var placed: [(window: DockWindow, display: CGDirectDisplayID)] = []
        var onHidden = Set<pid_t>()
        for window in windows where known[window.pid] != nil {
            guard let id = display(of: window.frame, in: displays) else { continue }
            if hidden.contains(id) { onHidden.insert(window.pid) } else { placed.append((window, id)) }
        }
        let secret = onHidden.filter { chosen[$0] ?? true }
        placed.removeAll { secret.contains($0.window.pid) }
        // Не выбрана, но кроме скрытого окна ничего нет — закреплённая тоже выглядит незапущенной (D10).
        let concealed = secret.union(onHidden.subtracting(placed.map(\.window.pid)))
        let covered = Set(placed.filter { item in
            !item.window.isAway && !item.window.isElsewhere && displays.contains {
                // Под вырезом камеры полноэкранное окно начинается ниже верха экрана. Так же стоит и просто развёрнутое
                // окно при спрятанном системном Dock — отличает их только вид Space.
                $0.id == item.display && ($0.frame == item.window.frame
                    || $0.isFullScreenSpace && AXWindowInfo.covers(item.window.frame, display: $0.frame))
            }
        }.map(\.display))
        func rank(_ window: DockWindow) -> Int { window.isAway ? 2 : window.isElsewhere ? 1 : 0 }
        let ordered = (0...2).flatMap { level in placed.filter { rank($0.window) == level } }

        let physical = displays.filter { !hidden.contains($0.id) }
        return (settings.perDisplay ? physical : Array(physical.prefix(1))).compactMap { display in
            let placement = settings.placement(display.uuid)
            guard placement != .none else { return nil }
            var here: [pid_t: [CGWindowID]] = [:], outside: [pid_t: CGWindowID] = [:]
            for (window, id) in ordered {
                if (!settings.perDisplay || id == display.id) && (!settings.currentSpaceOnly || !window.isElsewhere) {
                    here[window.pid, default: []].append(window.id)
                } else if !window.isElsewhere, !window.isAway, outside[window.pid] == nil {
                    outside[window.pid] = window.id
                }
            }
            func item(_ app: DockApp, pinned: Bool) -> DockItem {
                let ids = here[app.pid] ?? []
                var item = DockItem(pid: app.pid, bundleID: app.bundleID, name: app.name, windows: ids, outside: ids.isEmpty ? outside[app.pid] : nil,
                                    isActive: activeWindow.map(ids.contains) ?? false, isPinned: pinned)
                item.launched = app.launched
                return item
            }
            let running = apps.sorted(by: isBefore)
            var used = Set<pid_t>()
            // Панель одна на все мониторы — показывает закрепления каждого.
            let place = DockPlace(display: settings.perDisplay ? display.uuid : nil, space: display.space)
            let pins = settings.pinned(at: place).map { bundleID -> DockItem in
                let name = installed(bundleID) ?? running.first { $0.bundleID == bundleID }?.name ?? bundleID
                guard let app = running.first(where: { $0.bundleID == bundleID }) else {
                    return DockItem(pid: nil, bundleID: bundleID, name: name, windows: [], isActive: false, isPinned: true)
                }
                used.insert(app.pid)
                if concealed.contains(app.pid) {
                    return DockItem(pid: nil, bundleID: bundleID, name: name, windows: [], isActive: false, isPinned: true, isConcealed: true)
                }
                return item(app, pinned: true)
            }
            let open = running.filter { here[$0.pid] != nil && !used.contains($0.pid) && !settings.isHidden($0.bundleID) }.map { item($0, pinned: false) }
            return DockPanelState(displayID: display.id, items: (pins + open).map { item in
                var item = item
                item.pin = item.bundleID.flatMap { settings.pinInfo($0, at: place) }
                return item
            }, isCovered: covered.contains(display.id), placement: placement,
                                  iconSize: settings.iconSize.points, space: display.space,
                                  spaceNumber: settings.currentSpaceOnly && settings.perDisplay ? display.spaceNumber : nil, trash: trash, displayUUID: place.display)
        }
    }

    private static func isBefore(_ a: DockApp, _ b: DockApp) -> Bool {
        (a.launched ?? .distantPast, a.pid) < (b.launched ?? .distantPast, b.pid)
    }
}

/// Что под курсором на панели.
package enum DockSlot: Equatable, Sendable {
    case item(Int), trash, background
    /// «+N»; число — сколько иконок перед ней.
    case rest(Int)
}

/// Размеры и место панели.
package enum DockMetrics {
    package static let minIconSize: CGFloat = 32
    package static let spacing: CGFloat = 8
    package static let padding: CGFloat = 10
    /// Просвет между панелью и краем экрана.
    package static let gap: CGFloat = 6
    /// Точки под иконкой вместе с отступом.
    package static let dots: CGFloat = 6
    /// Номер Space в начале.
    package static let number: CGFloat = 20

    /// Иконки сначала уменьшаются до `minIconSize`, а что не поместилось и так — уходит под «+N» (она занимает одно место).
    /// `length` — сторона экрана, вдоль которой стоит панель.
    package static func fit(count: Int, length: CGFloat, state: DockPanelState) -> (iconSize: CGFloat, shown: Int) {
        let most = min(state.iconSize, state.widgets.iconSize)
        guard count > 0 else { return (most, 0) }
        let extra = state.placement.isVertical ? dots : 0
        let room = length - 2 * (padding + gap) + spacing - (state.spaceNumber == nil ? 0 : number + spacing) - state.widgets.room
        let size = min(most, (room / CGFloat(count + state.tail) - spacing - extra).rounded(.down))
        if size >= minIconSize { return (size, count) }
        return (minIconSize, min(count, max(0, Int(room / (minIconSize + spacing + extra)) - 1 - state.tail)))
    }

    package static func fit(_ state: DockPanelState, visible: CGRect) -> (iconSize: CGFloat, shown: Int) {
        fit(count: state.items.count, length: state.placement.isVertical ? visible.height : visible.width, state: state)
    }

    /// По центру своего края видимой части экрана (координаты Cocoa): видимый системный Dock панель не закрывает.
    package static func frame(size: CGSize, visible: CGRect, placement: DockPlacement) -> CGRect {
        let y = (visible.midY - size.height / 2).rounded()
        switch placement {
        case .left: return CGRect(origin: CGPoint(x: visible.minX + gap, y: y), size: size)
        case .right: return CGRect(origin: CGPoint(x: visible.maxX - gap - size.width, y: y), size: size)
        case .bottom, .none:
            return CGRect(origin: CGPoint(x: (visible.midX - size.width / 2).rounded(), y: visible.minY + gap), size: size)
        }
    }

    /// Иконка под курсором; кнопка «+N», номер Space и просветы — nil.
    package static func item(at point: CGPoint, fit: (iconSize: CGFloat, shown: Int), state: DockPanelState, panel: CGRect) -> Int? {
        guard panel.contains(point) else { return nil }
        let vertical = state.placement.isVertical
        let start = padding + (state.spaceNumber == nil ? 0 : number + spacing)
        let offset = (vertical ? panel.maxY - point.y : point.x - panel.minX) - start
        let size = fit.iconSize + (vertical ? dots : 0), step = size + spacing
        guard offset >= 0 else { return nil }
        let index = Int(offset / step)
        return index < min(fit.shown, state.items.count) && offset - CGFloat(index) * step <= size ? index : nil
    }

    /// Место под курсором, вместе с «+N», «Фоновыми» и корзиной. Просветы, номер Space и поля — nil.
    package static func slot(at point: CGPoint, fit: (iconSize: CGFloat, shown: Int), state: DockPanelState, panel: CGRect) -> DockSlot? {
        guard panel.contains(point) else { return nil }
        if let index = item(at: point, fit: fit, state: state, panel: panel) { return .item(index) }
        let vertical = state.placement.isVertical
        // Корзина и «Фоновые» прижаты к концу панели, «+N» — сразу за последней иконкой.
        let fromEnd = (vertical ? point.y - panel.minY : panel.maxX - point.x) - padding
        for (index, slot) in tail(state).enumerated() {
            let start = CGFloat(index) * (fit.iconSize + (vertical ? dots : 0) + spacing)
            if fromEnd >= start, fromEnd <= start + fit.iconSize + (vertical ? dots : 0) { return slot }
        }
        guard fit.shown < state.items.count else { return nil }
        let center = iconCenter(fit.shown, iconSize: fit.iconSize, state: state, panel: panel)
        return abs(vertical ? point.y - center.y : point.x - center.x) <= fit.iconSize / 2 ? .rest(fit.shown) : nil
    }

    /// Точка на краю панели против середины места: над ней встаёт подпись.
    package static func center(_ slot: DockSlot, iconSize: CGFloat, state: DockPanelState, panel: CGRect) -> CGPoint {
        switch slot {
        case .item(let index), .rest(let index): return iconCenter(index, iconSize: iconSize, state: state, panel: panel)
        case .trash, .background:
            let index = CGFloat(tail(state).firstIndex(of: slot) ?? 0)
            guard state.placement.isVertical else { return CGPoint(x: panel.maxX - padding - index * (iconSize + spacing) - iconSize / 2, y: panel.maxY) }
            return CGPoint(x: state.placement == .left ? panel.maxX : panel.minX,
                           y: panel.minY + padding + index * (iconSize + dots + spacing) + dots + iconSize / 2)
        }
    }

    /// Места в конце панели, от края внутрь.
    private static func tail(_ state: DockPanelState) -> [DockSlot] {
        (state.trash == nil ? [] : [.trash]) + (state.background == nil ? [] : [.background])
    }

    /// Середина иконки `index` на экране: у неё открывается выбор окна. Кнопка «+N» — сразу за последней иконкой.
    package static func iconCenter(_ index: Int, iconSize: CGFloat, state: DockPanelState, panel: CGRect) -> CGPoint {
        let start = padding + (state.spaceNumber == nil ? 0 : number + spacing)
        guard state.placement.isVertical else {
            return CGPoint(x: panel.minX + start + CGFloat(index) * (iconSize + spacing) + iconSize / 2, y: panel.maxY)
        }
        return CGPoint(x: state.placement == .left ? panel.maxX : panel.minX,
                       y: panel.maxY - start - CGFloat(index) * (iconSize + dots + spacing) - iconSize / 2)
    }
}

/// Когда наведение открывает превью (A2). Без системы: проверяется тестами.
package struct DockHover: Equatable {
    package static let delay: TimeInterval = 0.2
    private var item: String?
    private var since: TimeInterval = 0
    /// По этой иконке уже кликнули или превью закрыли: снова — только после ухода курсора.
    private var isSpent = false

    package init() {}

    /// Иконка под курсором. true — курсор задержался, пора показать её окна.
    package mutating func update(_ item: String?, now: TimeInterval) -> Bool {
        if item != self.item {
            self.item = item
            since = now
            isSpent = false
        }
        guard item != nil, !isSpent, now - since >= Self.delay else { return false }
        isSpent = true
        return true
    }

    package mutating func spend() { isSpent = true }
    /// Клик по иконке: опрос курсора мог её ещё не увидеть, поэтому называем её сами.
    package mutating func spend(_ item: String) { self.item = item; isSpent = true }
}

/// Прячется ли панель и когда выезжает (D7, D8, автоскрытие).
package enum DockReveal {
    /// Шире 3 pt, на которые сторож не пускает курсор к краю (K7).
    package static let zone: CGFloat = 6
    /// Курсор чуть вышел за выехавшую панель — она ещё не уходит.
    package static let slack: CGFloat = 12

    /// Обычное окно заходит под панель. Рамки в одной системе координат.
    package static func isUnder(panel: CGRect, windows: [CGRect]) -> Bool { windows.contains { $0.intersects(panel) } }

    /// Видна ли панель. `tucked` — её сейчас надо прятать, `keepsEdge` — край отдан программе на весь экран (стрим).
    package static func isShown(tucked: Bool, wasShown: Bool, keepsEdge: Bool, isBusy: Bool, cursor: CGPoint, panel: CGRect, screen: CGRect,
                                placement: DockPlacement) -> Bool {
        guard tucked else { return true }
        if keepsEdge { return false }
        if isBusy { return wasShown }
        if wasShown {
            // От панели до края экрана курсор тоже «на панели».
            let area = panel.insetBy(dx: -slack, dy: -slack).union(strip(panel: panel, screen: screen, placement: placement))
            return area.contains(cursor)
        }
        return strip(panel: panel, screen: screen, placement: placement).contains(cursor)
    }

    /// Полоса у края напротив панели, а не весь край: остальное место остаётся программам.
    private static func strip(panel: CGRect, screen: CGRect, placement: DockPlacement) -> CGRect {
        switch placement {
        case .left: return CGRect(x: screen.minX - 1, y: panel.minY, width: zone + 1, height: panel.height)
        case .right: return CGRect(x: screen.maxX - zone, y: panel.minY, width: zone + 1, height: panel.height)
        case .bottom, .none: return CGRect(x: panel.minX, y: screen.minY - 1, width: panel.width, height: zone + 1)
        }
    }
}
