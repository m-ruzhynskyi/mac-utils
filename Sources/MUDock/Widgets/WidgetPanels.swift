import AppKit
import MUCore
import MUDesign
import SwiftUI

/// Карточка у панели: крупная картинка или список тяжёлых программ. Фокус не берёт. Одно окно на всё время: его номер
/// не меняется, и из трансляции его убирают один раз.
@MainActor
final class WidgetCard {
    struct Target: Equatable {
        let display: CGDirectDisplayID
        let element: WidgetLayout.Element
        /// Открыта кликом: не уходит за курсором, закрывает клик мимо.
        let isSticky: Bool
        /// Размер картинки, в точках.
        let picture: CGSize
    }

    private(set) var target: Target?
    private let panel = DockPickerPanel()
    private var wasOrdered = false
    private var monitors: [Any] = []

    var windowNumber: Int { panel.windowNumber }
    var frame: CGRect { target == nil ? .zero : panel.frame }

    static func picture(aspect: CGFloat, most: CGSize) -> CGSize {
        let width = min(most.width, most.height * aspect)
        return CGSize(width: max(1, width.rounded()), height: max(1, (width / aspect).rounded()))
    }

    func open(_ target: Target, content: AnyView, anchor: CGPoint, strip: DockWidgetStrip, veil: DockVeil, isOnWidget: @escaping @MainActor () -> Bool, dismiss: @escaping @MainActor () -> Void) {
        close()
        self.target = target
        let host = FirstMouseHostingView(rootView: content)
        panel.contentView = host
        let size = host.fittingSize
        panel.setFrame(CGRect(origin: DockPickerLayout.origin(size: size, anchor: anchor, placement: strip.placement, visible: strip.visible), size: size), display: true)
        panel.invalidateShadow()
        let isNew = !wasOrdered
        wasOrdered = true
        veil.reveal(panel, isNew: isNew) { panel.orderFrontRegardlessOnScreen("Dock: карточка виджета") }
        guard target.isSticky, !AppEnvironment.isRunningTests else { return }
        // Клик мимо: в чужом окне и в своём — по остальному Dock, в настройках.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitors = [NSEvent.addGlobalMonitorForEvents(matching: clicks) { _ in MainActor.assumeIsolated { dismiss() } },
                    NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
                        let window = event.window
                        MainActor.assumeIsolated { if self?.isOutside(window, isOnWidget: isOnWidget()) == true { dismiss() } }
                        return event
                    }].compactMap { $0 }
    }

    /// Клик по самому виджету карточку закрывает сам: иначе второй клик открыл бы её снова.
    func isOutside(_ window: NSWindow?, isOnWidget: Bool) -> Bool { window !== panel && !(window is DockPanel && isOnWidget) }

    /// Курсор над карточкой или на пути к ней от панели.
    func holds(_ cursor: CGPoint, panel dock: CGRect) -> Bool {
        let slack = DockPickerLayout.gap
        guard !panel.frame.insetBy(dx: -slack, dy: -slack).contains(cursor) else { return true }
        // По панели — только напротив карточки: над программами она не нужна.
        let around = panel.frame.insetBy(dx: -slack, dy: -slack)
        return dock.insetBy(dx: -slack, dy: -slack).contains(cursor) && (around.minX...around.maxX ~= cursor.x || around.minY...around.maxY ~= cursor.y)
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        target = nil
        panel.orderOut(nil)
        panel.contentView = nil
    }
}

/// Короткое сообщение над панелью после сочетания. Не общее уведомление: то зрители трансляции видят, а виджеты — нет.
@MainActor
final class WidgetNotice {
    struct Message: Equatable {
        let text: String
        let symbol: String
        let isProblem: Bool
        var button: String?

        init(_ result: DockWidgetsCenter.Toggled) {
            isProblem = ![.added, .removed, .watching, .unwatched].contains(result)
            switch result {
            case .added: (text, symbol) = (L("Окно добавлено в Dock"), "macwindow.badge.plus")
            case .removed: (text, symbol) = (L("Окно убрано из Dock"), "macwindow")
            case .watching: (text, symbol) = (L("Слежу за этой областью. Изменится — плитка покраснеет"), "viewfinder")
            case .unwatched: (text, symbol) = (L("Больше не слежу за областью"), "viewfinder")
            case .noArea: (text, symbol) = (L("Областей для слежения нет"), "viewfinder")
            case .noWindow: (text, symbol) = (L("Нет активного окна"), "macwindow")
            case .ownWindow: (text, symbol) = (L("Окно Mac Utils так показать нельзя. Перейдите в другую программу"), "macwindow")
            case .unavailable: (text, symbol) = (L("Это окно показать в Dock нельзя"), "macwindow")
            case .noPermission: (text, symbol, button) = (L("Чтобы показать окно в Dock, нужно разрешение «Запись экрана»"), "lock.fill", L("Разрешить"))
            case .full: (text, symbol, button) = (L("В Dock уже три мини-окна. Уберите одно и повторите"), "macwindow", L("Настроить"))
            case .noPanel: (text, symbol) = (L("Панели Dock нет ни на одном экране"), "dock.rectangle")
            case .off: (text, symbol) = (L("Dock выключен"), "dock.rectangle")
            }
        }

        init(_ failure: DockParking.Failure) {
            isProblem = true
            symbol = "macwindow"
            switch failure {
            case .noAccess: (text, button) = (L("Чтобы убрать окно с экрана, нужен «Универсальный доступ»"), L("Разрешить"))
            case .notHere: text = L("Убрать можно окно, которое сейчас видно: не свёрнутое, не на весь экран и на этом рабочем столе")
            case .failed: text = L("Это окно убрать не получилось. Оно осталось на месте")
            }
        }
    }

    private let panel = DockPickerPanel()
    private var wasOrdered = false
    private var hiding: Task<Void, Never>?

    var windowNumber: Int { panel.windowNumber }

    func show(_ message: Message, on display: CGDirectDisplayID?, veil: DockVeil, press: @escaping @MainActor () -> Void) {
        hiding?.cancel()
        let act: @MainActor () -> Void = { [weak self] in
            self?.hide()
            press()
        }
        let card = ToastCard(text: message.text, symbol: message.symbol, tint: message.isProblem ? Color.orange : Color.green,
                             actionTitle: message.button, action: message.button == nil ? nil : act)
        let host = FirstMouseHostingView(rootView: card)
        panel.contentView = host
        let size = host.fittingSize, area = (NSScreen.screens.first { $0.displayID == display } ?? .main)?.visibleFrame ?? .zero
        // Выше самой высокой панели.
        panel.setFrame(CGRect(x: (area.midX - size.width / 2).rounded(), y: area.minY + 110, width: size.width, height: size.height), display: true)
        let isNew = !wasOrdered
        wasOrdered = true
        veil.reveal(panel, isNew: isNew) { panel.orderFrontRegardlessOnScreen("Dock: сообщение виджета") }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: message.text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(message.isProblem ? 6 : 2.5))
            if !Task.isCancelled { self?.hide() }
        }
    }

    func hide() {
        hiding?.cancel()
        panel.orderOut(nil)
        panel.contentView = nil
    }
}

/// Короткая красная полоска у края, где стоит спрятанная панель. Кликов не берёт, зрителям трансляции не видна.
@MainActor
final class WidgetEdgeMark {
    static let size = CGSize(width: 120, height: 5)
    let placement: DockPlacement
    private let panel = DockPickerPanel()

    init(display: CGDirectDisplayID, placement: DockPlacement) {
        self.placement = placement
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        let strip = Capsule().fill(Color.dsRec).accessibilityLabel(L("В мини-окне есть изменения"))
        panel.contentView = NSHostingView(rootView: strip)
        if let screen = NSScreen.screens.first(where: { $0.displayID == display })?.frame { panel.setFrame(Self.frame(in: screen, placement), display: false) }
    }

    static func frame(in screen: CGRect, _ placement: DockPlacement) -> CGRect {
        switch placement {
        case .left: return CGRect(x: screen.minX, y: screen.midY - size.width / 2, width: size.height, height: size.width)
        case .right: return CGRect(x: screen.maxX - size.height, y: screen.midY - size.width / 2, width: size.height, height: size.width)
        default: return CGRect(x: screen.midX - size.width / 2, y: screen.minY, width: size.width, height: size.height)
        }
    }

    var windowNumber: Int { panel.windowNumber }
    func show(_ veil: DockVeil) { veil.reveal(panel, isNew: true) { panel.orderFrontRegardlessOnScreen("Dock: метка мини-окна") } }
    func close() { panel.orderOut(nil); panel.contentView = nil }
}

/// Вытащенная плитка (W8): маленькое окно поверх всех, двигается за любое место, размер — за угол или край.
/// Тянем сами: системное перетаскивание за фон в окне с содержимым SwiftUI не срабатывает.
@MainActor
final class MiniWindowPopout {
    nonisolated static let bar: CGFloat = 40
    let panel: PopoutPanel
    private let areas: @MainActor () -> [PopoutPlace.Area]

    /// `saved` — места на экранах, от угла видимой части; `placed` — человек подвинул окно или сменил размер.
    /// `origin` — где встать у плитки, пока человек не выбрал место сам; `isZoom` — увеличенная картинка, плитка остаётся в Dock.
    init(tile: MiniWindowTile, part: CGSize, center: CGPoint, areas: @escaping @MainActor () -> [PopoutPlace.Area], saved: [String: CGRect],
         isZoom: Bool = false, origin: ((CGSize) -> CGPoint)? = nil, open: @escaping () -> Void, back: @escaping () -> Void, placed: @escaping @MainActor (String, CGRect) -> Void) {
        self.areas = areas
        let space = PopoutPlace.area(at: center, in: areas())?.frame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let picture = PopoutPlace.picture(part, in: space.size, bar: Self.bar)
        let size = CGSize(width: picture.width, height: picture.height + Self.bar)
        var frame = CGRect(origin: origin?(size) ?? CGPoint(x: center.x - size.width / 2, y: center.y), size: size)
        if let area = PopoutPlace.area(at: center, in: areas()) {
            if let place = saved[area.key] {
                frame = PopoutPlace.fitted(place.offsetBy(dx: area.frame.minX, dy: area.frame.minY), aspect: part.width / max(1, part.height), in: area.frame, bar: Self.bar)
            }
            frame = PopoutPlace.inside(frame, area.frame)
        }
        panel = PopoutPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.isMovable = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = FirstMouseHostingView(rootView: MiniWindowPopoutView(tile: tile, isZoom: isZoom, open: open, back: back))
        panel.setFrame(frame, display: false)
        panel.areas = areas
        panel.placed = placed
    }

    var windowNumber: Int { panel.windowNumber }
    var pictureSize: CGSize { CGSize(width: panel.frame.width, height: max(1, panel.frame.height - Self.bar)) }
    private(set) var isShown = false
    func hide() {
        isShown = false
        panel.orderOut(nil)
    }
    /// Пока окна не было, трансляция могла начаться: каждый раз — как новое.
    func show(_ veil: DockVeil) {
        isShown = true
        keepInside()
        veil.reveal(panel, isNew: true) { panel.orderFrontRegardlessOnScreen("Dock: вытащенное мини-окно") }
    }
    func close() { panel.orderOut(nil); panel.contentView = nil }

    /// Область сменили или само окно растянули: пропорции картинки — без полей и без растяжения.
    func fit(aspect: CGFloat) {
        let frame = panel.frame
        guard !panel.isDragging, let area = PopoutPlace.area(at: CGPoint(x: frame.midX, y: frame.midY), in: areas()) else { return }
        let next = PopoutPlace.fitted(frame, aspect: aspect, in: area.frame, bar: Self.bar)
        guard next != frame else { return }
        panel.setFrame(next, display: true)
        panel.invalidateShadow()
    }

    /// Монитор отключили или сменили разрешение: окно не остаётся за экраном.
    func keepInside() {
        let frame = panel.frame
        guard !panel.isDragging, let area = PopoutPlace.area(at: CGPoint(x: frame.midX, y: frame.midY), in: areas()) else { return }
        let next = PopoutPlace.inside(frame, area.frame)
        if next != frame { panel.setFrame(next, display: true) }
    }
}

/// Перетаскивание ловим до содержимого, как в `DockPanel`: иначе отпущенная кнопка сработала бы как клик.
final class PopoutPanel: NSPanel {
    var areas: @MainActor () -> [PopoutPlace.Area] = { [] }
    var placed: @MainActor (String, CGRect) -> Void = { _, _ in }
    /// Место курсора на экране: у события оно считается от окна, а окно под ним едет.
    var pointer: @MainActor (NSEvent) -> CGPoint = { _ in NSEvent.mouseLocation }
    private var pressed: (point: CGPoint, frame: CGRect, grip: PopoutPlace.Grip)?
    private(set) var isDragging = false

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            let point = pointer(event)
            isDragging = false
            pressed = event.modifierFlags.contains(.control) ? nil : (point, frame, PopoutPlace.grip(at: point, in: frame))
        case .leftMouseDragged:
            guard let pressed else { break }
            let point = pointer(event), move = CGSize(width: point.x - pressed.point.x, height: point.y - pressed.point.y)
            if !isDragging { isDragging = hypot(move.width, move.height) >= DockDrag.threshold }
            guard isDragging else { break }
            drag(pressed.frame, pressed.grip, by: move, to: point)
            return
        case .leftMouseUp:
            pressed = nil
            guard isDragging else { break }
            isDragging = false
            if let away = event.releasedAway(in: self) { super.sendEvent(away) }
            if let area = PopoutPlace.area(at: CGPoint(x: frame.midX, y: frame.midY), in: areas()) {
                placed(area.key, frame.offsetBy(dx: -area.frame.minX, dy: -area.frame.minY))
            }
            return
        default: break
        }
        super.sendEvent(event)
    }

    private func drag(_ start: CGRect, _ grip: PopoutPlace.Grip, by move: CGSize, to point: CGPoint) {
        // Двигаем — на экран под курсором, размер меняем — на том, где окно стоит.
        let anchor = grip.isMove ? point : CGPoint(x: start.midX, y: start.midY)
        guard let area = PopoutPlace.area(at: anchor, in: areas())?.frame else { return }
        if grip.isMove {
            setFrame(PopoutPlace.inside(start.offsetBy(dx: move.width, dy: move.height), area), display: true)
        } else {
            setFrame(PopoutPlace.resized(start, grip, by: move, in: area, bar: MiniWindowPopout.bar), display: true)
            invalidateShadow()
        }
    }
}

extension NSEvent {
    /// Содержимому — «отпустили далеко в стороне»: нажатие кнопки под курсором отменяется.
    @MainActor
    func releasedAway(in window: NSWindow) -> NSEvent? {
        NSEvent.mouseEvent(with: .leftMouseUp, location: CGPoint(x: -100_000, y: -100_000), modifierFlags: [], timestamp: timestamp,
                           windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 0)
    }
}

/// Уголок «размер меняется здесь».
private struct PopoutCorner: View {
    var body: some View {
        Path { path in
            for step in [CGFloat(0), 4] {
                path.move(to: CGPoint(x: 8, y: step))
                path.addLine(to: CGPoint(x: step, y: 8))
            }
        }
        .stroke(Color.dsMute, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        .frame(width: 8, height: 8).padding(5)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct MiniWindowPopoutView: View {
    @ObservedObject var tile: MiniWindowTile
    var isZoom = false
    let open: () -> Void
    let back: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous)
        VStack(spacing: 0) {
            ZStack {
                Color.dsBg
                if !tile.status.isGone { MiniWindowPictureView(picture: tile.picture) }
                if let status = MiniWindowText.status(tile.status) {
                    Text(status).font(DS.Font.rowSub).foregroundStyle(.dsText).multilineTextAlignment(.center)
                        .padding(.horizontal, DS.Space.s).padding(.vertical, DS.Space.xs).background(Color.dsPanel, in: Capsule()).padding(DS.Space.s)
                }
            }
            HStack(spacing: DS.Space.s) {
                Button(action: open) {
                    HStack(spacing: DS.Space.xs) {
                        if tile.hasDot { Circle().fill(Color.dsRec).frame(width: 8, height: 8) }
                        Text(tile.name).font(DS.Font.rowSub).foregroundStyle(.dsText).lineLimit(1).truncationMode(.middle)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Перейти к окну: %@", tile.name))
                Spacer(minLength: 0)
                Button(isZoom ? L("Вытащить") : L("Вернуть в Dock"), action: back).buttonStyle(.graphite(.secondary, size: .compact)).fixedSize()
            }
            .padding(.horizontal, DS.Space.s)
            .frame(height: MiniWindowPopout.bar)
        }
        .background(Color.dsPanel)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.dsLine, lineWidth: 1))
        .overlay(alignment: .bottomTrailing) { PopoutCorner() }
    }
}
