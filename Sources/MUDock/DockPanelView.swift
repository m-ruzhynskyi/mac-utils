import AppKit
import MUDesign
import SwiftUI

/// Выключатель в меню панели: включён ли и как переключить.
package struct DockSwitch {
    package let isOn: Bool
    package let toggle: () -> Void
    package init(isOn: Bool, toggle: @escaping () -> Void) { self.isOn = isOn; self.toggle = toggle }
}

/// Корзина: клик и брошенные на неё файлы.
package struct DockTrashActions {
    let open: () -> Void
    let drop: ([URL]) -> Void
    let empty: () -> Void
    package init(open: @escaping () -> Void = {}, drop: @escaping ([URL]) -> Void = { _ in }, empty: @escaping () -> Void = {}) {
        self.open = open; self.drop = drop; self.empty = empty
    }
}

/// Что умеет панель: значок программы, клик по ней, клик по пустому месту, закрепление, корзина, настройки.
package struct DockPanelActions {
    /// Идёт трансляция: подсказки и меню — отдельные окна системы, их увидели бы зрители. На это время их нет.
    let hidesTips: Bool
    let icon: (DockItem) -> NSImage
    let open: (DockItem) -> Void
    let dismiss: () -> Void
    let pin: (DockItem, DockPinScope) -> Void
    let unpin: (DockItem, DockPinScope) -> Void
    /// Убрать значок с панелей; программа работает дальше.
    let conceal: (DockItem) -> Void
    /// Скрыть и завершить программу.
    let app: DockAppControl
    let autoHide: DockSwitch?
    let hoverPreview: DockSwitch?
    /// Видна ли панель зрителям трансляции.
    var onStream: DockSwitch?
    let trash: DockTrashActions
    /// Открыть или закрыть список фоновых программ.
    var background: () -> Void = {}
    let settings: () -> Void
    /// Полоса виджетов при этой стороне значка; nil — виджетов нет.
    var widgets: ((CGFloat) -> AnyView)?
    /// Запрос «Универсального доступа» из меню; nil — уже выдан.
    let allowWindows: (() -> Void)?

    @MainActor package init(hidesTips: Bool = false, icon: @escaping (DockItem) -> NSImage, open: @escaping (DockItem) -> Void = { _ in }, dismiss: @escaping () -> Void = {},
                 pin: @escaping (DockItem, DockPinScope) -> Void = { _, _ in }, unpin: @escaping (DockItem, DockPinScope) -> Void = { _, _ in }, conceal: @escaping (DockItem) -> Void = { _ in }, app: DockAppControl? = nil,
                 autoHide: DockSwitch? = nil, hoverPreview: DockSwitch? = nil, trash: DockTrashActions = DockTrashActions(),
                 settings: @escaping () -> Void = {}, allowWindows: (() -> Void)? = nil) {
        self.hidesTips = hidesTips; self.icon = icon; self.open = open; self.dismiss = dismiss; self.pin = pin; self.unpin = unpin; self.conceal = conceal; self.app = app ?? .system; self.trash = trash; self.settings = settings
        self.allowWindows = allowWindows; self.autoHide = autoHide; self.hoverPreview = hoverPreview
    }
}

/// Содержимое панели: номер Space, иконки программ и корзина. Сбоку — то же сверху вниз.
package struct DockPanelView: View {
    let state: DockPanelState
    let shown: Int
    let iconSize: CGFloat
    let actions: DockPanelActions
    let pointed: DockPointed
    @ObservedObject var drag: DockDragModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    package init(state: DockPanelState, fit: (iconSize: CGFloat, shown: Int), actions: DockPanelActions, pointed: DockPointed? = nil,
                 drag: DockDragModel? = nil) {
        self.drag = drag ?? DockDragModel()
        (iconSize, shown) = fit
        self.state = state; self.actions = actions; self.pointed = pointed ?? DockPointed()
    }

    private var isVertical: Bool { state.placement.isVertical }

    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.floating, style: .continuous)
        let items = DockDrag.preview(state.items, id: drag.id, target: drag.target)
        let stack = isVertical ? AnyLayout(VStackLayout(spacing: DockMetrics.spacing)) : AnyLayout(HStackLayout(spacing: DockMetrics.spacing))
        stack {
            if let number = state.spaceNumber {
                Text(verbatim: "\(number)").font(DS.Font.chip).foregroundStyle(.dsAccText).minimumScaleFactor(0.7).lineLimit(1)
                    .frame(width: isVertical ? iconSize : DockMetrics.number, height: isVertical ? DockMetrics.number : iconSize)
                    .accessibilityLabel(L("Рабочий стол %lld", number))
            }
            if state.items.isEmpty {
                Text(L("Здесь пусто")).font(DS.Font.rowSub).foregroundStyle(.dsMute).padding(.horizontal, isVertical ? 0 : DS.Space.s)
            }
            ForEach(Array(items.prefix(shown).enumerated()), id: \.element.id) { index, item in
                Button { actions.open(item) } label: { tile(item, slot: .item(index)) }
                    .buttonStyle(.plain)
                    // Сам значок сейчас под курсором, здесь — его место.
                    .opacity(drag.id == item.id ? 0 : 1)
                    .accessibilityLabel(item.windowCount > 0 ? L("%@, окон: %lld", item.name, item.windowCount) : item.name)
                    .accessibilityAddTraits(item.isActive ? .isSelected : [])
                    .menu(isHidden: actions.hidesTips) {
                        pinMenu(item)
                        Divider()
                        if item.bundleID != nil {
                            Button(L("Не показывать в Dock")) { actions.conceal(item) }
                            Divider()
                        }
                        appMenu(item)
                    }
            }
            if shown < state.items.count { rest.modifier(DockPointedStyle(pointed: pointed, slot: .rest(shown))) }
            if !state.widgets.isEmpty, let widgets = actions.widgets { widgets(iconSize) }
            if let background = state.background {
                DockBackgroundTileView(tile: background, size: iconSize, icon: actions.icon, pointed: pointed, open: actions.background)
            }
            if let trash = state.trash {
                DockTrashTile(state: trash, size: iconSize, actions: actions.trash, pointed: pointed)
                    .menu(isHidden: actions.hidesTips) {
                        Button(L("Очистить Корзину"), action: actions.trash.empty).disabled(trash == .empty)
                    }
            }
        }
        .padding(DockMetrics.padding)
        .background(shape.fill(Color.dsPanel).onTapGesture(perform: actions.dismiss))
        .overlay(shape.strokeBorder(Color.dsLine, lineWidth: 1))
        .menu(isHidden: actions.hidesTips) { panelMenu }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: drag.target)
        .fixedSize()
    }

    @ViewBuilder
    private var panelMenu: some View {
        if let autoHide = actions.autoHide { toggle(L("Скрывать автоматически"), autoHide) }
        if let hover = actions.hoverPreview { toggle(L("Превью окон при наведении"), hover) }
        if let stream = actions.onStream { toggle(L("Показывать Dock в трансляции"), stream) }
        if let allow = actions.allowWindows { Button(L("Разрешить выбор окон…"), action: allow) }
        Button(L("Настройки Dock…"), action: actions.settings)
    }

    private func toggle(_ title: String, _ value: DockSwitch) -> some View {
        Toggle(title, isOn: Binding(get: { value.isOn }, set: { _ in value.toggle() }))
    }

    /// Галочка — как закреплена сейчас; снять её можно и повторным выбором.
    @ViewBuilder
    private func pinMenu(_ item: DockItem) -> some View {
        if item.bundleID != nil {
            if state.displayUUID != nil { pinToggle(L("Закрепить на этом мониторе"), .display, item) }
            pinToggle(L("Закрепить на всех мониторах"), .everywhere, item)
            if state.space != nil { pinToggle(L("Закрепить в этом Space"), .space, item) }
            if let pin = item.pin {
                Divider()
                if pin.scope == .space {
                    Button(L("Открепить в этом Space")) { actions.unpin(item, .space) }
                } else if state.displayUUID != nil {
                    Button(L("Открепить на этом мониторе")) { actions.unpin(item, .display) }
                }
                if pin.scope == .everywhere || pin.hasOthers || state.displayUUID == nil {
                    Button(L("Открепить на всех мониторах")) { actions.unpin(item, .everywhere) }
                }
            }
        }
    }

    private func pinToggle(_ title: String, _ scope: DockPinScope, _ item: DockItem) -> some View {
        toggle(title, DockSwitch(isOn: item.pin?.scope == scope) { item.pin?.scope == scope ? actions.unpin(item, scope) : actions.pin(item, scope) })
    }

    /// Как в системном Dock: «Завершить», а с ⌥ на его месте — «Завершить принудительно».
    @ViewBuilder
    private func appMenu(_ item: DockItem) -> some View {
        let allowed = actions.app.actions(for: item)
        if allowed.contains(.hide) { Button(L("Скрыть")) { actions.app.perform(.hide, item) } }
        if allowed.contains(.quit) {
            let quit = Button(L("Завершить")) { actions.app.perform(.quit, item) }
            let force = Button(L("Завершить принудительно")) { actions.app.perform(.forceQuit, item) }
            if !allowed.contains(.forceQuit) {
                quit
            } else if #available(macOS 15, *) {
                quit.modifierKeyAlternate(.option) { force }
            } else {
                // macOS 14 замены по клавише в таком меню не умеет: пункты рядом.
                quit
                force
            }
        }
    }

    /// Программы, которым не хватило места: «+N», по клику — их список.
    private var rest: some View {
        Menu {
            ForEach(state.items.dropFirst(shown)) { item in Button(item.name) { actions.open(item) } }
        } label: {
            Text(verbatim: "+\(state.items.count - shown)").font(DS.Font.chip).foregroundStyle(.dsAccText)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .disabled(actions.hidesTips)
        .frame(width: iconSize, height: iconSize)
        .accessibilityLabel(L("Ещё программ: %lld", state.items.count - shown))
    }

    private func tile(_ item: DockItem, slot: DockSlot) -> some View {
        VStack(spacing: DS.Space.xxs) {
            Image(nsImage: actions.icon(item)).resizable().interpolation(.high).frame(width: iconSize, height: iconSize)
                .modifier(DockPointedStyle(pointed: pointed, slot: slot))
            HStack(spacing: 3) {
                // Точек не больше трёх: дальше число окон читает VoiceOver.
                ForEach(0..<min(item.windowCount, 3), id: \.self) { index in
                    Capsule().fill(item.isActive ? Color.dsAccLine : Color.dsMute)
                        .frame(width: item.isActive && index == 0 ? 12 : 4, height: 4)
                }
            }
            .frame(height: 4)
        }
        .contentShape(Rectangle())
    }
}

/// «Фоновые»: четыре маленьких значка и число тех, что давно не открывали.
private struct DockBackgroundTileView: View {
    let tile: DockBackgroundTile
    let size: CGFloat
    let icon: (DockItem) -> NSImage
    let pointed: DockPointed
    let open: () -> Void

    var body: some View {
        let small = (size * 0.38).rounded(.down)
        Button(action: open) {
            VStack(spacing: DS.Space.xxs) {
                RoundedRectangle(cornerRadius: size * 0.25, style: .continuous).fill(Color.dsField)
                    .overlay {
                        if tile.apps.isEmpty {
                            Image(systemName: "moon.zzz").font(.system(size: size * 0.4)).foregroundStyle(.dsMute)
                        } else {
                            VStack(spacing: 2) {
                                ForEach(0..<2, id: \.self) { row in
                                    HStack(spacing: 2) {
                                        ForEach(0..<2, id: \.self) { column in cell(row * 2 + column).frame(width: small, height: small) }
                                    }
                                }
                            }
                        }
                    }
                    .frame(width: size, height: size)
                    .modifier(DockPointedStyle(pointed: pointed, slot: .background))
                    .overlay(alignment: .topTrailing) {
                        if tile.suggested > 0 {
                            Text(verbatim: "\(tile.suggested)").font(.system(size: 10, weight: .bold)).foregroundStyle(.dsAccInk)
                                .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                                .background(Color.dsAcc, in: Capsule())
                                .offset(x: 4, y: -4)
                        }
                    }
                Color.clear.frame(width: size, height: 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tile.suggested > 0 ? L("Фоновые программы, давно не открывали: %lld", tile.suggested) : L("Фоновые программы"))
    }

    @ViewBuilder
    private func cell(_ index: Int) -> some View {
        if tile.apps.indices.contains(index) {
            Image(nsImage: icon(DockItem(tile.apps[index]))).resizable().interpolation(.high)
        } else { Color.clear }
    }
}

/// Системная корзина: клик открывает её в Finder, брошенные файлы уходят в неё.
private struct DockTrashTile: View {
    let state: DockTrashState
    let size: CGFloat
    let actions: DockTrashActions
    let pointed: DockPointed
    @State private var isTargeted = false

    var body: some View {
        Button(action: actions.open) {
            VStack(spacing: DS.Space.xxs) {
                Image(nsImage: NSImage(named: state == .full ? NSImage.trashFullName : NSImage.trashEmptyName) ?? NSImage())
                    .resizable().interpolation(.high).frame(width: size, height: size)
                    .opacity(isTargeted ? 0.6 : 1)
                    .modifier(DockPointedStyle(pointed: pointed, slot: .trash))
                // Место под точки, как у программ: корзина стоит вровень.
                Color.clear.frame(width: size, height: 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state == .full ? L("Корзина, есть файлы") : L("Корзина"))
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers { if let url = await Self.url(provider) { urls.append(url) } }
                actions.drop(urls)
            }
            return true
        }
    }

    private static func url(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
        }
    }
}

extension View {
    @ViewBuilder
    func tip(_ text: String, isHidden: Bool) -> some View { if isHidden { self } else { help(text) } }

    @ViewBuilder
    func menu(isHidden: Bool, @ViewBuilder _ items: () -> some View) -> some View {
        if isHidden { self } else { contextMenu(menuItems: items) }
    }
}
