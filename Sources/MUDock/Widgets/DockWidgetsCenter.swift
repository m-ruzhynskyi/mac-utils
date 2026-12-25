import AppKit
import MUCore
import MUDesign
import SwiftUI

/// Виджеты Dock: настройки, плитки мини-окон, «Монитор», карточка у панели и вытащенные окна.
/// По умолчанию виджетов нет, и тогда здесь ничего не работает: ни таймера, ни захвата, ни сбора показаний.
@MainActor
package final class DockWidgetsCenter: ObservableObject, DockWidgets {
    package static let shared = DockWidgetsCenter()

    @Published package var settings: DockWidgetSettings {
        didSet {
            guard settings != oldValue else { return }
            store.save(settings)
            if !isQuiet { rebuild() }
        }
    }
    package let monitor = MonitorModel()
    package let music = MusicModel()
    let system: MiniWindowSystem
    private let store: DockWidgetStore
    package private(set) var tiles: [UUID: MiniWindowTile] = [:]
    /// Вытащенные из панели (W8). После перезапуска плитки снова на панели.
    @Published package private(set) var out: Set<UUID> = []
    private var popouts: [UUID: MiniWindowPopout] = [:]
    /// Плитка, увеличенная кликом: сама остаётся в Dock, закрывает клик мимо или второй клик по ней.
    private(set) var zoomed: UUID?
    private var zoomMonitors: [Any] = []
    private lazy var card = WidgetCard()
    private lazy var notice = WidgetNotice()
    private let areaPicker = WatchAreaPicker()
    /// Показать рамку выбора поверх окна (в тестах — подмена). Рамка окна — в координатах CG, ответ — в долях окна.
    package lazy var askArea: @MainActor (CGRect, @escaping @MainActor (CGRect?) -> Void) -> Void = { [unowned self] frame, done in
        let height = CGDisplayBounds(CGMainDisplayID()).height
        areaPicker.open(over: CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height), veil: veil(), noteWindows: noteWindows) { [weak self] in
            done($0)
            self?.noteWindows()
        }
    }
    /// Сочетание для подписи в меню плитки. Подключает приложение.
    package var areaShortcut: @MainActor () -> String = { "" }
    package var removeAreaShortcut: @MainActor () -> String = { "" }
    private var areaWait: Task<Void, Never>?
    private var strips: [DockWidgetStrip] = []
    private var hover = DockHover()
    /// Плитка под курсором: панель в покое опрашивает редко, поэтому о задержке курсора узнаём сами.
    private var hovered: String?
    private var cardTimer: Timer?
    private var timer: Timer?
    private var lastTick: TimeInterval = 0
    private var revision = 0
    /// Меняется только то, чего на панели не видно: перестраивать её незачем.
    private var isQuiet = false
    /// У терминалов и браузеров заголовок меняется каждую секунду: в настройки — не чаще.
    package static let titlePeriod: TimeInterval = 10
    private var titlesSavedAt: TimeInterval = -1000
    private var editorWatches = false
    /// Подключает приложение.
    package var isDockRunning: @MainActor () -> Bool = { DockController.shared.isRunning }
    package var veil: @MainActor () -> DockVeil = { DockController.shared.veil }
    package var changed: @MainActor () -> Void = { DockController.shared.widgetsChanged() }
    package var noteWindows: @MainActor () -> Void = { DockController.shared.noteWindows() }
    package var openEditor: @MainActor (UUID?) -> Void = { DockWidgetsWindow.shared.show(selecting: $0) }
    package var openTab: @MainActor (WidgetsEditorModel.Tab) -> Void = { DockWidgetsWindow.shared.show(tab: $0) }
    /// Окна, убранные с экрана. Подключает приложение.
    package var parking = DockParking()
    package var requestAccess: @MainActor () -> Void = {
        guard ScreenOutput.mayShow("Dock: запрос «Универсального доступа»") else { return }
        Permissions.requestAccessibility()
        Permissions.open(.accessibility)
    }
    private var marks: [CGDirectDisplayID: WidgetEdgeMark] = [:]
    package var editorNumber: @MainActor () -> Int = { DockWidgetsWindow.shared.windowNumber }

    package init(store: DockWidgetStore = DockWidgetStore(), system: MiniWindowSystem = MiniWindowSystem()) {
        self.store = store
        self.system = system
        settings = store.load()
        rebuild()
        music.changed = { [weak self] in self?.fitMusicCard() }
        music.runningChanged = { [weak self] in
            guard let self, settings.music else { return }
            if card.target?.element == .music, !hasMusic { closeCard() }
            syncMusic()
            refreshPanel()
        }
    }

    // MARK: Состав

    /// Плитки на панели этого экрана. Экран плитки отключили или панели на нём нет — она на первой панели, чтобы не пропасть.
    private func docked(on display: CGDirectDisplayID) -> [MiniWindowConfig] {
        let inside = settings.windows.filter { !out.contains($0.id) }
        guard inside.contains(where: { $0.display != nil }) else { return inside }
        let panels = system.panels(), keys = Set(panels.map(system.displayKey)), own = system.displayKey(display)
        return inside.filter { tile in
            guard let wanted = tile.display else { return true }
            return wanted == own || !keys.contains(wanted) && display == panels.first
        }
    }
    package var readings: [MonitorReading] { monitor.shown(settings.monitor) }

    package func layout(on display: CGDirectDisplayID, iconSize: CGFloat, isVertical: Bool, hasTrash: Bool, limit: CGFloat = .infinity) -> WidgetLayout {
        WidgetLayout(tiles: docked(on: display), readings: readings, hasMusic: hasMusic, iconSize: iconSize, isVertical: isVertical, hasTrash: hasTrash, limit: limit)
    }

    private func rebuild() {
        let ids = Set(settings.windows.map(\.id))
        for (id, tile) in tiles where !ids.contains(id) {
            if zoomed == id { closeZoom() }
            tile.stop()
            tiles[id] = nil
            popouts.removeValue(forKey: id)?.close()
            out.remove(id)
        }
        for config in settings.windows {
            if let tile = tiles[config.id] { tile.apply(config); continue }
            tiles[config.id] = MiniWindowTile(config, system: system)
        }
        if case .tile(let id)? = card.target?.element, !ids.contains(id) { closeCard() }
        if card.target?.element == .music, !hasMusic { closeCard() }
        if card.target?.element == .monitor, readings.isEmpty { closeCard() }
        syncMusic()
        syncParking()
        syncMarks()
        refreshPanel()
    }

    /// Плитка нашла окно заново — запоминаем сразу; сменился только заголовок — не чаще `titlePeriod`. Панель не трогаем.
    private func rememberWindows() {
        let now = system.now(), savesTitles = now - titlesSavedAt >= Self.titlePeriod || !isDockRunning()
        var next = settings.windows, isSaved = false, isResized = false
        for index in next.indices {
            // Область сменили или окно растянули: у плитки другие пропорции. Мелочь не считаем: панель дёргалась бы.
            if let tile = tiles[next[index].id], tile.window != nil {
                let now = aspect(tile), was = next[index].aspect ?? 0
                if abs(now - was) > was * 0.03 { (next[index].aspect, isSaved, isResized) = (now, true, true) }
            }
            guard let fresh = tiles[next[index].id]?.config, fresh != next[index] else { continue }
            let isSame = fresh.windowID == next[index].windowID && fresh.pid == next[index].pid
            guard !isSame || savesTitles else { continue }
            (next[index].windowID, next[index].pid, next[index].title, next[index].appName) = (fresh.windowID, fresh.pid, fresh.title, fresh.appName)
            isSaved = true
        }
        guard isSaved else { return }
        titlesSavedAt = now
        isQuiet = true
        settings.windows = next
        isQuiet = false
        guard isResized else { return }
        for config in next { tiles[config.id]?.apply(config) }
        revision += 1
        changed()
    }

    private func refreshPanel() {
        revision += 1
        lastTick = 0
        syncTimer()
        changed()
    }

    // MARK: DockWidgets

    package func span(display: CGDirectDisplayID, placement: DockPlacement, iconSize: CGFloat, hasTrash: Bool, limit: CGFloat = .infinity) -> DockWidgetSpan {
        DockWidgetSpan(length: layout(on: display, iconSize: iconSize, isVertical: placement.isVertical, hasTrash: hasTrash, limit: limit).length, revision: revision,
                       iconSize: iconSize, limit: limit)
    }

    package func view(display: CGDirectDisplayID, placement: DockPlacement, baseSize: CGFloat, iconSize: CGFloat, hasTrash: Bool, limit: CGFloat = .infinity, hidesTips: Bool) -> AnyView {
        AnyView(WidgetStripView(center: self, layout: layout(on: display, iconSize: baseSize, isVertical: placement.isVertical, hasTrash: hasTrash, limit: limit), display: display,
                                iconSize: iconSize, isVertical: placement.isVertical, hasTrash: hasTrash, hidesTips: hidesTips))
    }

    /// Для тестов: где сейчас карточка.
    var cardFrame: CGRect { card.frame }
    package var busyDisplay: CGDirectDisplayID? { card.target?.display }

    package var windowNumbers: Set<Int> {
        Set((popouts.values.map(\.windowNumber) + marks.values.map(\.windowNumber) + [card.windowNumber, notice.windowNumber, areaPicker.windowNumber, editorNumber()]).filter { $0 > 0 })
    }

    package func update(_ strips: [DockWidgetStrip], cursor: CGPoint) {
        // Панель выехала или спряталась — сразу, не дожидаясь следующей секунды.
        let isMoved = Set(strips.filter(\.isShown).map(\.display)) != Set(self.strips.filter(\.isShown).map(\.display))
        // Панель переехала на другой край: карточка осталась бы у прежнего.
        if let target = card.target, let was = self.strips.first(where: { $0.display == target.display }),
           let next = strips.first(where: { $0.display == target.display }), was.placement != next.placement { closeCard() }
        self.strips = strips
        if !isDockRunning() { closePopouts(); notice.hide(); syncParking() }
        syncPopouts()
        syncMarks()
        syncTimer()
        syncMusic()
        updateCard(cursor)
        if isMoved || system.now() - lastTick >= 1 { tick() }
    }

    // MARK: Захват и сбор показаний

    private var isUsed: Bool { !settings.windows.isEmpty || !settings.monitor.readings.isEmpty || hasMusic || editorWatches }

    /// Включена, и плеер открыт: закрытый места на панели не занимает.
    private var hasMusic: Bool { settings.music && music.isRunning }

    /// Помощник «Музыки» — отдельный процесс: работает, только пока виджет на видимой панели.
    private func syncMusic() {
        guard hasMusic, isDockRunning() else { return music.watch(.off) }
        music.watch(strips.contains(where: \.isShown) && !system.isAway() ? .on : .idle)
    }

    /// Трек кончился или стал эфиром: у карточки другая высота.
    private func fitMusicCard() {
        guard let target = card.target, target.element == .music, musicShape != Self.shape(music.state),
              let strip = strips.first(where: { $0.display == target.display }), let place = layout(for: strip).places.first(where: { $0.element == .music }) else { return }
        openCard(place, strip, isSticky: false)
    }

    private var musicShape = [false, false]
    private static func shape(_ state: MusicState) -> [Bool] { [state.hasTrack, state.hasTime] }

    /// Свой таймер идёт, только пока есть на что смотреть. Экран заблокирован — стоит; снова запустит его панель своим `update`.
    var needsTimer: Bool {
        isUsed && isDockRunning() && !system.isAway() && (strips.contains(where: \.isShown) || settings.windows.contains(where: isWatched) || !popouts.isEmpty && !system.isPanelAway() || editorWatches)
    }

    private func syncTimer() {
        let isNeeded = needsTimer
        guard isNeeded != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        guard isNeeded, !AppEnvironment.isRunningTests else { if !isNeeded { tick() }; return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// За областью следим и при спрятанной панели (об этом просит настройка), но не за заблокированным экраном.
    package func isWatched(_ config: MiniWindowConfig) -> Bool {
        config.signal == .changed && isDockRunning() && !system.isAway() && (config.watchesHidden || isTileVisible(config))
    }

    private func isTileVisible(_ config: MiniWindowConfig) -> Bool {
        if out.contains(config.id) { return !system.isPanelAway() }
        return strips.contains { strip in strip.isShown && layout(for: strip).places.contains { $0.element == .tile(config.id) } }
    }

    /// Кому и в каком размере нужна картинка плитки; nil — никому, захват остановлен (W9).
    package func target(_ config: MiniWindowConfig) -> CGSize? {
        guard isDockRunning(), !system.isAway() else { return nil }
        var sizes: [CGSize] = []
        if !out.contains(config.id) {
            for strip in strips where strip.isShown && layout(for: strip).places.contains(where: { $0.element == .tile(config.id) }) {
                let length = MiniWindowMetrics.length(settings.windows.first { $0.id == config.id } ?? config, iconSize: 56, isVertical: strip.placement.isVertical)
                sizes.append(strip.placement.isVertical ? CGSize(width: 56, height: length) : CGSize(width: length, height: 56))
            }
        }
        if let target = card.target, target.element == .tile(config.id) { sizes.append(target.picture) }
        if !system.isPanelAway(), let popout = popouts[config.id] { sizes.append(popout.pictureSize) }
        guard !sizes.isEmpty else { return nil }
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).max() ?? 0)
    }

    package func tick() {
        lastTick = system.now()
        let isAway = system.isAway()
        if isAway { closeCard() }
        let wanted = settings.windows.compactMap { config in target(config).map { (config.id, $0) } }
        let watched = Set(settings.windows.filter(isWatched).map(\.id)), ids = Set(wanted.map(\.0)).union(watched)
        for (id, tile) in tiles where !ids.contains(id) { tile.stop() }
        if !ids.isEmpty {
            // Без разрешения список окон не нужен.
            let windows = system.canCapture() ? system.windows(settings.windows.map { tiles[$0.id]?.config.windowID ?? $0.windowID }) : [], onScreen = system.canCapture() ? system.onScreen() : []
            let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
            let concealed = system.canCapture() ? system.concealed() : []
            let sizes = Dictionary(wanted, uniquingKeysWith: { first, _ in first }), homes = parking.homes()
            for id in ids {
                guard let tile = tiles[id] else { continue }
                tile.tick(windows: windows, onScreen: onScreen, concealed: concealed, target: sizes[id], scale: scale,
                          taken: Set(tiles.values.filter { $0 !== tile }.map(\.config.windowID)), watches: watched.contains(id),
                          isParked: homes[tile.config.windowID] != nil)
            }
        }
        syncParking()
        syncMarks()
        if timer != nil, !needsTimer { timer?.invalidate(); timer = nil }
        rememberWindows()
        syncMusic()
        let isMonitorShown = isDockRunning() && !isAway && strips.contains(where: \.isShown)
        var needed = isMonitorShown ? Set(readings) : []
        // Пинг интернета — подключение наружу: пока его не выбрали, в списке его значения нет.
        if editorWatches, isDockRunning(), !isAway { needed.formUnion(MonitorReading.allCases.filter { $0 != .internetPing && $0 != .top && monitor.source?.isAvailable($0) == true }) }
        monitor.watch(needed, period: settings.monitor.period)
        // ПК настроили или датчик пропал: полоса меняет длину.
        if readings != shownReadings {
            shownReadings = readings
            if card.target?.element == .monitor, readings.isEmpty { closeCard() }
            revision += 1
            changed()
        }
    }

    private var shownReadings: [MonitorReading] = []

    /// Открыт список показаний: рядом с каждым — нынешнее значение.
    package func watchForEditor(_ isOn: Bool) {
        editorWatches = isOn
        syncTimer()
        tick()
    }

    // MARK: Карточка у панели

    private func updateCard(_ cursor: CGPoint) {
        if let target = card.target {
            let strip = strips.first { $0.display == target.display && $0.isShown }
            guard let strip else { return closeCard() }
            if target.isSticky { return }
            // Тянут линию перемотки: курсор может выйти за карточку.
            if NSEvent.pressedMouseButtons == 0, !card.holds(cursor, panel: strip.panel) { closeCard() }
        }
        guard NSEvent.pressedMouseButtons == 0 else { return hover.spend() }
        var found: (place: WidgetLayout.Place, strip: DockWidgetStrip)?
        for strip in strips where strip.isShown {
            if let place = place(at: cursor, in: strip) { found = (place, strip) }
        }
        // Над самой карточкой соседние плитки её не сменяют.
        if card.target != nil, card.frame.contains(cursor) { return }
        // Уже увеличена: мелкая карточка её закрыла бы.
        if let zoomed, found?.place.element == .tile(zoomed) { return hover.spend() }
        let key = found.map { "\($0.strip.display)-\($0.place.element)" }
        if key != hovered {
            hovered = key
            if key != nil { checkHoverLater() }
        }
        guard hover.update(key, now: system.now()), let found, found.place.element != .monitor else { return }
        openCard(found.place, found.strip, isSticky: false)
    }

    private func checkHoverLater() {
        guard !AppEnvironment.isRunningTests else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + DockHover.delay + 0.03) { [weak self] in
            MainActor.assumeIsolated { if let self, self.hovered != nil { self.updateCard(NSEvent.mouseLocation) } }
        }
    }

    /// Карточка открыта наведением: курсор мог уйти куда угодно, а не только на панель.
    private func watchCard(_ isOn: Bool) {
        cardTimer?.invalidate()
        cardTimer = nil
        guard isOn, !AppEnvironment.isRunningTests else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.updateCard(NSEvent.mouseLocation) } }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        cardTimer = timer
    }

    private func isOnWidget(_ point: CGPoint) -> Bool { strips.contains { $0.isShown && place(at: point, in: $0) != nil } }

    private func place(at point: CGPoint, in strip: DockWidgetStrip) -> WidgetLayout.Place? {
        layout(for: strip).place(at: point, in: strip)
    }

    /// Раскладка полосы: с корзиной или без — видно по длине.
    private func layout(for strip: DockWidgetStrip) -> WidgetLayout {
        let isVertical = strip.placement.isVertical, size = strip.iconSize ?? DockController.shared.settings.iconSize.points
        let plain = layout(on: strip.display, iconSize: size, isVertical: isVertical, hasTrash: false, limit: strip.limit)
        return plain.length == (isVertical ? strip.frame.height : strip.frame.width) ? plain : layout(on: strip.display, iconSize: size, isVertical: isVertical, hasTrash: true, limit: strip.limit)
    }

    private func openCard(_ place: WidgetLayout.Place, _ strip: DockWidgetStrip, isSticky: Bool) {
        let limit = CGSize(width: strip.visible.width * 0.7, height: strip.visible.height * 0.6)
        let content: AnyView, picture: CGSize
        switch place.element {
        case .tile(let id):
            guard let tile = tiles[id] else { return }
            picture = WidgetCard.picture(aspect: aspect(tile), most: CGSize(width: min(304, limit.width), height: min(200, limit.height)))
            content = AnyView(MiniWindowCardView(tile: tile, picture: picture, pull: { [weak self] in self?.pull(id) },
                                                 choose: { [weak self] in self?.closeCard(); self?.openEditor(id) }))
        case .monitor:
            picture = .zero
            monitor.watchTop(true)
            content = AnyView(MonitorCardView(model: monitor) { [weak self] in
                self?.closeCard()
                self?.monitor.source?.openTaskManager()
            })
        case .music:
            picture = .zero
            musicShape = Self.shape(music.state)
            content = AnyView(MusicCardView(model: music))
        }
        card.open(WidgetCard.Target(display: strip.display, element: place.element, isSticky: isSticky, picture: picture), content: content,
                  anchor: WidgetLayout.anchor(place, in: strip), strip: strip, veil: veil(),
                  isOnWidget: { [weak self] in self?.isOnWidget(NSEvent.mouseLocation) == true }) { [weak self] in self?.closeCard() }
        watchCard(!isSticky)
        noteWindows()
        tick()
    }

    package func aspect(_ tile: MiniWindowTile) -> CGFloat {
        let part = part(tile)
        return min(max(part.width / max(1, part.height), MiniWindowMetrics.aspects.lowerBound), MiniWindowMetrics.aspects.upperBound)
    }

    /// Видимая на плитке часть окна, в точках.
    private func part(_ tile: MiniWindowTile) -> CGSize {
        MiniWindowPlan.source(tile.config.shown, of: tile.window?.frame.size ?? CGSize(width: 640, height: 400)).size
    }

    package func closeCard() {
        guard let target = card.target else { return }
        watchCard(false)
        if target.element == .monitor { monitor.watchTop(false) }
        card.close()
        // Крупная картинка больше не нужна.
        lastTick = 0
    }

    // MARK: Действия

    package func click(_ element: WidgetLayout.Element, on display: CGDirectDisplayID) {
        // Карточка «Музыки» открыта наведением и остаётся: клик — пауза или продолжить.
        if element == .music {
            if card.target?.isSticky == true { closeCard() }
            music.source?.press()
            return
        }
        let isSame = card.target?.element == element && card.target?.isSticky == true, wasZoomed = zoomed
        closeCard()
        closeZoom()
        hover.spend()
        guard let strip = strips.first(where: { $0.display == display }), let place = layout(for: strip).places.first(where: { $0.element == element }) else { return }
        switch element {
        case .music: break
        case .monitor:
            if !isSame { openCard(place, strip, isSticky: true) }
        case .tile(let id):
            guard let tile = tiles[id] else { return }
            let wasRed = tile.hasDot
            reset(id)
            switch tile.status {
            // Красная плитка закрытого окна: первый клик — «видел», а не выбор другого окна.
            case .missing where wasRed: break
            case .missing, .ambiguous, .denied, .concealed: openEditor(id)
            case .stopped:
                tile.resume()
                tick()
            case .waiting, .live, .paused:
                if tile.config.click == .open { open(tile) } else if wasZoomed != id { zoom(id, place, strip) }
            }
        }
    }

    func open(_ tile: MiniWindowTile) {
        // Имя на вытащенном окне — та же просьба продолжить, что и клик по плитке.
        if tile.status == .stopped { tile.resume(); return tick() }
        guard let window = tile.window else { return }
        tile.clearDot()
        system.show(window)
    }

    // MARK: Увеличить

    /// Большая картинка у плитки: размер и место — те, что человек выбрал в прошлый раз.
    private func zoom(_ id: UUID, _ place: WidgetLayout.Place, _ strip: DockWidgetStrip) {
        guard let tile = tiles[id], !out.contains(id) else { return }
        let anchor = WidgetLayout.anchor(place, in: strip)
        let popout = MiniWindowPopout(tile: tile, part: part(tile), center: anchor, areas: system.areas, saved: settings.popouts[id.uuidString] ?? [:], isZoom: true,
                                      origin: { DockPickerLayout.origin(size: $0, anchor: anchor, placement: strip.placement, visible: strip.visible) },
                                      open: { [weak self] in self?.closeZoom(); self?.open(tile) }, back: { [weak self] in self?.pull(id) },
                                      placed: { [weak self] in self?.place(id, on: $0, $1) })
        (popouts[id], zoomed) = (popout, id)
        popout.show(veil())
        noteWindows()
        syncTimer()
        tick()
        guard !AppEnvironment.isRunningTests else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        zoomMonitors = [NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in MainActor.assumeIsolated { self?.closeZoom() } },
                        NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
                            let window = event.window
                            // Клик по самой плитке закрывает сам.
                            MainActor.assumeIsolated { if let self, window !== popout.panel, !(window is DockPanel && self.isOnWidget(NSEvent.mouseLocation)) { self.closeZoom() } }
                            return event
                        }].compactMap { $0 }
    }

    package func closeZoom() {
        zoomMonitors.forEach(NSEvent.removeMonitor)
        zoomMonitors = []
        guard let id = zoomed else { return }
        zoomed = nil
        popouts.removeValue(forKey: id)?.close()
        noteWindows()
        // Крупная картинка больше не нужна.
        lastTick = 0
    }

    // MARK: Убрать само окно

    package func isParked(_ id: UUID) -> Bool { (tiles[id]?.config.windowID).map { parking.homes()[$0] != nil } ?? false }

    /// Убрать окно с экрана: остаётся только плитка.
    package func park(_ id: UUID) async {
        guard let tile = tiles[id], isDockRunning() else { return }
        let failure = await parking.park(tile.config.windowID, tile.config.pid)
        // Пока ждали, плитку могли убрать или выключить Dock.
        syncParking()
        parkingChanged()
        guard let failure else { return }
        notice.show(WidgetNotice.Message(failure), on: strips.first?.display ?? system.displays().first?.id, veil: veil()) { [weak self] in self?.requestAccess() }
        noteWindows()
    }

    package func togglePark(_ id: UUID) {
        if isParked(id) { unpark(id) } else { Task { await park(id) } }
    }

    package func unpark(_ id: UUID) {
        guard let window = tiles[id]?.config.windowID else { return }
        parking.unpark(window)
        parkingChanged()
    }

    /// Окно убрали или оно вернулось само: плитка узнаёт сразу.
    package func parkingChanged() {
        objectWillChange.send()
        if isDockRunning() { tick() }
        changed()
    }

    /// Без плитки, которая его показывает, окно убранным не остаётся. Ушедшее на «Скрытый экран» не возвращаем: на настоящем мониторе
    /// его увидели бы зрители, а убранного не видит никто.
    private func syncParking() {
        let isRunning = isDockRunning()
        for window in parking.homes().keys where !isRunning || !tiles.values.contains(where: { $0.config.windowID == window && (!$0.status.isGone || $0.status == .concealed) }) { parking.unpark(window) }
    }

    /// Просмотрено, не открывая окно.
    package func reset(_ id: UUID) {
        tiles[id]?.clearDot()
        syncMarks()
    }

    /// Место последней перемены больше не замечать.
    package func ignorePlace(_ id: UUID) {
        guard let place = tiles[id]?.changedPlace, !place.isEmpty, let index = settings.windows.firstIndex(where: { $0.id == id }) else { return }
        settings.windows[index].ignored = Set(settings.windows[index].ignored).union(place).sorted()
    }

    /// Красная метка у края: панель спрятана, а плитка на ней покраснела.
    private func syncMarks() {
        let isOff = !isDockRunning() || system.isAway() || system.isPanelAway()
        var needed: [CGDirectDisplayID: DockWidgetStrip] = [:]
        for strip in strips where !isOff && !strip.isShown {
            if layout(for: strip).places.contains(where: { place in
                guard case .tile(let id) = place.element, let tile = tiles[id] else { return false }
                return tile.hasDot && tile.config.watchesHidden
            }) { needed[strip.display] = strip }
        }
        for (display, mark) in marks where needed[display] == nil {
            mark.close()
            marks[display] = nil
            noteWindows()
        }
        for (display, strip) in needed where marks[display]?.placement != strip.placement {
            marks[display]?.close()
            let mark = WidgetEdgeMark(display: display, placement: strip.placement)
            marks[display] = mark
            mark.show(veil())
            noteWindows()
        }
    }

    /// Для тестов: на каких экранах метка.
    var markedDisplays: Set<CGDirectDisplayID> { Set(marks.keys) }

    /// Вытащить плитку: маленькое окно поверх всех (W8).
    package func pull(_ id: UUID) {
        guard let tile = tiles[id], !out.contains(id) else { return }
        let shown = zoomed == id ? popouts[id]?.panel.frame : card.target != nil ? card.frame.offsetBy(dx: 0, dy: 40) : nil
        let start = shown.map { CGPoint(x: $0.midX, y: $0.minY) } ?? NSEvent.mouseLocation
        closeCard()
        closeZoom()
        out.insert(id)
        let popout = MiniWindowPopout(tile: tile, part: part(tile), center: start, areas: system.areas, saved: settings.popouts[id.uuidString] ?? [:],
                                      open: { [weak self] in self?.open(tile) }, back: { [weak self] in self?.putBack(id) },
                                      placed: { [weak self] in self?.place(id, on: $0, $1) })
        popouts[id] = popout
        popout.show(veil())
        noteWindows()
        refreshPanel()
    }

    /// Окно подвинули: в следующий раз на этом экране оно встанет туда же.
    private func place(_ id: UUID, on screen: String, _ frame: CGRect) {
        let known = Set(settings.windows.map(\.id.uuidString))
        var next = settings.popouts.filter { known.contains($0.key) }
        next[id.uuidString, default: [:]][screen] = frame
        isQuiet = true
        settings.popouts = next
        isQuiet = false
        // Другой размер — другая чёткость картинки.
        lastTick = 0
    }

    package func putBack(_ id: UUID) {
        popouts.removeValue(forKey: id)?.close()
        guard out.remove(id) != nil else { return }
        noteWindows()
        refreshPanel()
    }

    /// Звонок на «Скрытом экране»: панели нет — вытащенных окон тоже. Кончился — они там же.
    private func syncPopouts() {
        let isHidden = system.isPanelAway()
        for (id, popout) in popouts where popout.isShown {
            popout.keepInside()
            // Окна нет — размер неизвестен, пропорции не трогаем.
            if let tile = tiles[id], tile.window != nil { popout.fit(aspect: aspect(tile)) }
        }
        let wrong = popouts.values.filter { $0.isShown == isHidden }
        guard !wrong.isEmpty else { return }
        for popout in wrong { isHidden ? popout.hide() : popout.show(veil()) }
        noteWindows()
    }

    /// Для тестов: сколько вытащенных окон на экране.
    func popout(_ id: UUID) -> MiniWindowPopout? { popouts[id] }
    var shownPopouts: Int { popouts.values.filter(\.isShown).count }

    private func closePopouts() {
        closeZoom()
        guard !popouts.isEmpty else { return }
        popouts.values.forEach { $0.close() }
        popouts = [:]
        out = []
    }

    // MARK: Сочетание

    package enum Toggled: Equatable { case added, removed, watching, unwatched, noArea, noWindow, ownWindow, unavailable, noPermission, full, noPanel, off }
    /// Окно, с которым сейчас работают.
    package enum Focused: Equatable { case none, own, window(CGWindowID, pid_t) }

    /// Поставить окно на панель его экрана или убрать, если оно там уже есть. Разрешения не просит: это делает кнопка в сообщении.
    package func toggle(_ focused: Focused) -> Toggled {
        guard isDockRunning() else { return .off }
        guard case .window(let id, let pid) = focused else { return focused == .own ? .ownWindow : .noWindow }
        let same = tiles.filter { $0.value.config.windowID == id && $0.value.config.pid == pid }.map(\.key)
        if !same.isEmpty {
            settings.windows.removeAll { same.contains($0.id) }
            return .removed
        }
        guard !system.panels().isEmpty else { return .noPanel }
        guard system.canCapture() else { return .noPermission }
        // Служебных окон и окон «Скрытого экрана» в списке нет.
        let windows = system.windows([id] + settings.windows.map(\.windowID)), found = tileIDs(of: id, pid, in: windows)
        if !found.isEmpty {
            settings.windows.removeAll { found.contains($0.id) }
            return .removed
        }
        guard settings.windows.count < DockWidgetSettings.maxWindows else { return .full }
        guard let window = windows.first(where: { $0.id == id && $0.pid == pid }) else { return .unavailable }
        add(window, display: DockComposer.display(of: window.frame, in: system.displays()).map(system.displayKey))
        return .added
    }

    /// То же по сочетанию клавиш: с сообщением, которое зрителям трансляции не видно.
    package func toggleFromKeyboard(_ focused: Focused) {
        say(toggle(focused), focused)
    }

    /// Плитки этого окна. Программу перезапустили, пока панель была спрятана: плитка ещё помнит прежний номер окна.
    private func tileIDs(of id: CGWindowID, _ pid: pid_t, in windows: [DockWidgetWindow]) -> [UUID] {
        settings.windows.filter { config in
            guard case .found(let window) = tiles[config.id]?.match(in: windows) ?? MiniWindowMatch.find(config, in: windows) else { return false }
            return window.id == id && window.pid == pid
        }.map(\.id)
    }

    /// Обвести на окне область, за которой следить. Плитки у окна нет — появится сама. nil — рамка показана, иначе причина.
    package func requestArea(_ focused: Focused) -> Toggled? {
        guard isDockRunning() else { return .off }
        guard case .window(let id, let pid) = focused else { return focused == .own ? .ownWindow : .noWindow }
        guard !system.panels().isEmpty else { return .noPanel }
        guard system.canCapture() else { return .noPermission }
        let windows = system.windows([id] + settings.windows.map(\.windowID))
        // Окно на экране, и мы его не убирали: иначе обводить нечего.
        guard let window = windows.first(where: { $0.id == id && $0.pid == pid }), parking.homes()[id] == nil,
              let frame = system.onScreen().first(where: { $0.id == id })?.frame else { return .unavailable }
        guard settings.windows.count < DockWidgetSettings.maxWindows || !tileIDs(of: id, pid, in: windows).isEmpty else { return .full }
        closeCard()
        askArea(frame) { [weak self] area in
            guard let self, let area else { return }
            // Пока обводили, плитку могли добавить или убрать.
            let own = tileIDs(of: id, pid, in: windows).first
            guard let tile = own ?? add(window, display: DockComposer.display(of: window.frame, in: system.displays()).map(system.displayKey)) else { return say(.full, focused) }
            watch(area, tile, isNew: own == nil)
            say(.watching, focused)
        }
        return nil
    }

    /// Обвели одно место — его и показываем, и за ним следим.
    private func watch(_ area: CGRect, _ id: UUID, isNew: Bool) {
        guard let index = settings.windows.firstIndex(where: { $0.id == id }) else { return }
        var next = settings.windows[index]
        (next.crop, next.watch) = (area, nil)
        // Клетки «не замечать» относились к прежней области.
        next.ignored = []
        (next.signal, next.isArea) = (.changed, true)
        // У плитки, которая уже была, размер и частоту человек выбрал сам.
        if isNew { (next.size, next.isSmooth) = (.large, true) }
        settings.windows[index] = next
        tiles[id]?.clearDot()
        tick()
    }

    /// То же по сочетанию клавиш.
    package func pickArea(_ focused: Focused) {
        areaWait?.cancel()
        if areaPicker.isOpen { return areaPicker.finish(nil) }
        if let problem = requestArea(focused) { say(problem, focused) }
    }

    /// Убрать плитку слежения: ту, чьё окно сейчас впереди, иначе последнюю. Само окно сначала возвращаем на место.
    package func removeArea(_ focused: Focused) -> Toggled {
        guard isDockRunning() else { return .off }
        let watching = settings.windows.filter(\.isWatching)
        var id = watching.last?.id
        if case .window(let window, let pid) = focused, let own = watching.last(where: { tiles[$0.id]?.config.windowID == window && tiles[$0.id]?.config.pid == pid }) { id = own.id }
        guard let id else { return .noArea }
        if isParked(id) { unpark(id) }
        remove(id)
        return .unwatched
    }

    /// То же по сочетанию клавиш. Рамка открыта — просто закрываем её.
    package func removeAreaFromKeyboard(_ focused: Focused) {
        areaWait?.cancel()
        if areaPicker.isOpen { return areaPicker.finish(nil) }
        say(removeArea(focused), focused)
    }

    /// Из меню плитки: сначала показываем само окно, рамка — когда оно вышло вперёд.
    package func pickArea(_ id: UUID) {
        guard let window = tiles[id]?.window else { return openEditor(id) }
        areaWait?.cancel()
        system.show(window)
        areaWait = Task { [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled else { return }
                if system.frontPID() == window.pid, system.onScreen().contains(where: { $0.id == window.id }), parking.homes()[window.id] == nil { break }
            }
            self?.pickArea(.window(window.id, window.pid))
        }
    }

    private func say(_ result: Toggled, _ focused: Focused) {
        // Экран окна спрашиваем до сообщения: плитки могло и не быть.
        var frame: CGRect?
        if case .window(let id, _) = focused { frame = system.onScreen().first { $0.id == id }?.frame }
        let displays = system.displays(), display = frame.flatMap { DockComposer.display(of: $0, in: displays) } ?? displays.first?.id
        notice.show(WidgetNotice.Message(result), on: display, veil: veil()) { [weak self] in
            guard let self else { return }
            result == .noPermission ? system.requestCapture() : openEditor(nil)
        }
        noteWindows()
    }

    /// Настройка плитки из её меню.
    package func update(_ id: UUID, _ change: (inout MiniWindowConfig) -> Void) {
        guard let index = settings.windows.firstIndex(where: { $0.id == id }) else { return }
        change(&settings.windows[index])
    }

    package func remove(_ id: UUID) { settings.windows.removeAll { $0.id == id } }

    /// Плитка окна: новая или вместо пропавшей.
    @discardableResult
    package func add(_ window: DockWidgetWindow, replacing id: UUID? = nil, display: String? = nil) -> UUID? {
        if let id, let index = settings.windows.firstIndex(where: { $0.id == id }) {
            var next = settings.windows[index]
            // Другая программа — другая картинка: прежняя рамка ни к чему.
            if next.bundleID != window.bundleID { next.crop = MiniWindowConfig.whole }
            (next.bundleID, next.appName, next.title, next.windowID, next.pid) = (window.bundleID, window.appName, window.title, window.id, window.pid)
            settings.windows[index] = next
            return id
        }
        guard settings.windows.count < DockWidgetSettings.maxWindows else { return nil }
        var config = MiniWindowConfig(bundleID: window.bundleID, appName: window.appName, title: window.title, windowID: window.id, pid: window.pid)
        config.display = display
        settings.windows.append(config)
        return config.id
    }
}
