import AppKit
import MUCore
import MUDesign
import MUL10n
import ScreenCaptureKit
import SwiftUI

/// Окно «Виджеты Dock»: одно на приложение. Из трансляции его убирают вместе с панелью.
@MainActor
package final class DockWidgetsWindow: NSObject, NSWindowDelegate {
    package static let shared = DockWidgetsWindow()
    private var window: NSWindow?
    private lazy var model = WidgetsEditorModel(center: .shared)

    /// Номер есть и у свёрнутого, и у закрытого окна: из трансляции оно убрано заранее, до того как снова появится.
    package var windowNumber: Int { window?.windowNumber ?? 0 }

    /// `selecting` — плитка, которую настраиваем; nil — та вкладка, что была.
    package func show(selecting id: UUID? = nil, tab: WidgetsEditorModel.Tab? = nil) {
        let window = window ?? make()
        self.window = window
        if let id { model.select(id) } else if let tab { model.tab = tab }
        window.title = L("Виджеты Dock")
        let isNew = !window.isVisible
        if isNew { window.center() }
        DockWidgetsCenter.shared.veil().reveal(window, isNew: isNew) {
            ScreenOutput.activateApp()
            window.makeKeyAndOrderFrontOnScreen()
        }
        DockWidgetsCenter.shared.noteWindows()
    }

    package func windowWillClose(_ notification: Notification) {
        model.close()
    }

    private func make() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 980, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 900, height: 560)
        window.delegate = self
        let host = NSHostingController(rootView: WidgetsEditorView(model: model, center: .shared).followsAppLanguage())
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(CGSize(width: 980, height: 640))
        return window
    }
}

/// Состояние окна настройки. Список окон и картинки — только после клика «Добавить» или выбора плитки.
@MainActor
package final class WidgetsEditorModel: ObservableObject {
    package enum Tab: Hashable { case windows, monitor, music }

    @Published package var tab = Tab.windows
    @Published package private(set) var selected: UUID?
    /// Открыт выбор окна: для новой плитки (`selected` — nil) или вместо пропавшего.
    @Published package private(set) var isChoosing = false
    /// Разрешения нет: просим, только когда человек сам добавляет мини-окно.
    @Published package private(set) var needsPermission = false
    @Published package private(set) var windows: [DockWidgetWindow] = []
    @Published package private(set) var pictures: [CGWindowID: CGImage] = [:]
    @Published package private(set) var preview: CGImage?
    private let center: DockWidgetsCenter
    private var loading: Task<Void, Never>?

    package init(center: DockWidgetsCenter) { self.center = center }

    package var config: MiniWindowConfig? { center.settings.windows.first { $0.id == selected } }

    package func select(_ id: UUID) {
        tab = .windows
        selected = id
        load(asks: false)
    }

    package func add() {
        selected = nil
        load(asks: true)
    }

    package func choose(_ window: DockWidgetWindow) {
        guard let id = center.add(window, replacing: selected) else { return }
        selected = id
        preview = pictures[window.id]
        loading?.cancel()
        // Выбор окна прервал загрузку списка: остальные миниатюры догружаем.
        loading = Task {
            await loadPreview()
            await loadPictures(onlyMissing: true)
        }
    }

    package func remove() {
        guard let selected else { return }
        center.remove(selected)
        self.selected = nil
        preview = nil
        isChoosing = false
    }

    package func update(_ change: (inout MiniWindowConfig) -> Void) {
        guard let index = center.settings.windows.firstIndex(where: { $0.id == selected }) else { return }
        change(&center.settings.windows[index])
    }

    package func close() {
        loading?.cancel()
        (selected, isChoosing, windows, pictures, preview) = (nil, false, [], [:], nil)
    }

    private func load(asks: Bool) {
        loading?.cancel()
        preview = nil
        isChoosing = true
        needsPermission = !center.system.canCapture()
        guard !needsPermission else {
            windows = []
            if asks { center.system.requestCapture() }
            return
        }
        windows = center.system.windows(center.settings.windows.map(\.windowID))
        loading = Task {
            await loadPreview()
            await loadPictures()
        }
    }

    private func loadPreview() async {
        // Список уже без «Скрытого экрана» (D9): окна не из него не снимаем.
        guard let config, windows.contains(where: { $0.id == config.windowID }), let content = await Self.content(), let window = content[config.windowID], !Task.isCancelled else { return }
        let image = await WindowThumbnail.capture(window, maxSide: 700)
        guard !Task.isCancelled, let image else { return }
        preview = image
    }

    private func loadPictures(onlyMissing: Bool = false) async {
        guard let content = await Self.content() else { return }
        for id in windows.map(\.id) where !onlyMissing || pictures[id] == nil {
            guard !Task.isCancelled, let window = content[id] else { continue }
            let image = await WindowThumbnail.capture(window, maxSide: 90)
            guard !Task.isCancelled else { return }
            if let image { pictures[id] = image }
        }
    }

    private static func content() async -> [CGWindowID: SCWindow]? {
        guard !AppEnvironment.isRunningTests, Permissions.screenRecording,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return nil }
        return Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Для снимков интерфейса.
    package func demo(windows: [DockWidgetWindow], pictures: [CGWindowID: CGImage], preview: CGImage?, selected: UUID?) {
        (self.windows, self.pictures, self.preview, self.selected, isChoosing) = (windows, pictures, preview, selected, true)
    }
}

package struct WidgetsEditorView: View {
    @ObservedObject var model: WidgetsEditorModel
    @ObservedObject var center: DockWidgetsCenter

    package init(model: WidgetsEditorModel, center: DockWidgetsCenter) { self.model = model; self.center = center }

    package var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            ToolsSegmented(selection: $model.tab, options: [(.windows, L("Мини-окно")), (.monitor, L("Монитор")), (.music, L("Музыка"))]).frame(width: 420)
            switch model.tab {
            case .windows: MiniWindowEditor(model: model, center: center)
            case .monitor: MonitorEditor(center: center, monitor: center.monitor)
            case .music: MusicEditor(center: center)
            }
        }
        .padding(DS.Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.dsBg)
    }
}

// MARK: - Мини-окно

private struct MiniWindowEditor: View {
    @ObservedObject var model: WidgetsEditorModel
    @ObservedObject var center: DockWidgetsCenter
    /// Двигаем рамку «Следить», а не «Показывать».
    @State private var watches = true

    var body: some View {
        let tiles = center.settings.windows
        HStack(spacing: DS.Space.s) {
            ForEach(tiles) { tile in
                Button { model.select(tile.id) } label: { Text(tile.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180) }
                    .buttonStyle(.graphite(tile.id == model.selected ? .primary : .secondary, size: .compact))
                    .accessibilityAddTraits(tile.id == model.selected ? .isSelected : [])
            }
            if tiles.count < DockWidgetSettings.maxWindows {
                Button(L("Добавить мини-окно")) { model.add() }.buttonStyle(.graphite(tiles.isEmpty && !model.isChoosing ? .primary : .secondary, size: .compact))
            }
            Spacer(minLength: 0)
            if model.config != nil { Button(L("Убрать с панели")) { model.remove() }.buttonStyle(.graphite(.secondary, size: .compact)) }
        }
        if !model.isChoosing {
            Text(L("Мини-окно показывает на панели Dock живой кусочек другого окна: сборку, чат, видео. Можно добавить до трёх."))
                .font(DS.Font.body).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
        } else if model.needsPermission {
            ListCard {
                PermissionRow(.screenRecording, state: .needed, purpose: L("Чтобы показать кусочек другого окна. Картинка остаётся на этом Mac и никуда не сохраняется"),
                              action: { center.system.requestCapture() }, relaunchHint: true)
            }
        } else {
            HStack(alignment: .top, spacing: DS.Space.l) {
                column("1. " + L("Какое окно")) { list }.frame(width: 270)
                column("2. " + L("Какая часть")) { crop }.frame(maxWidth: .infinity)
                column("3. " + L("Как показывать")) { ScrollView { options }.scrollBounceBehavior(.basedOnSize) }.frame(width: 250)
            }
        }
    }

    private func column(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            GroupLabel(title)
            content()
        }
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: DS.Space.xs) {
                ForEach(model.windows) { window in
                    let isOn = window.id == model.config?.windowID
                    Button { model.choose(window) } label: {
                        HStack(spacing: DS.Space.s) {
                            thumbnail(window)
                            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                                Text(window.title.isEmpty ? window.appName : window.title).font(DS.Font.bodyStrong).foregroundStyle(.dsText).lineLimit(1)
                                Text(window.appName).font(DS.Font.rowSub).foregroundStyle(.dsMute).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            if isOn { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.dsAccLine) }
                        }
                        .padding(DS.Space.s)
                        .background(isOn ? Color.dsPanel : .clear, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
                if model.windows.isEmpty { Text(L("Откройте нужное окно и нажмите «Добавить мини-окно» ещё раз.")).font(DS.Font.rowSub).foregroundStyle(.dsMute) }
            }
        }
    }

    private func thumbnail(_ window: DockWidgetWindow) -> some View {
        Group {
            if let image = model.pictures[window.id] {
                Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "macwindow").foregroundStyle(.dsMute)
            }
        }
        .frame(width: 56, height: 36)
        .background(Color.dsField, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }

    @ViewBuilder private var crop: some View {
        if let config = model.config {
            if let preview = model.preview {
                let isWatch = config.signal == .changed && watches, area = isWatch ? config.watched : config.crop
                if config.signal == .changed {
                    ToolsSegmented(selection: $watches, options: [(false, L("Показывать")), (true, L("Следить"))]).frame(width: 240)
                }
                HStack {
                    Text(isWatch ? L("Обведите только то, что важно, например счётчик. Часы и рекламу не берите.") : L("Потяните рамку за углы, как на снимке экрана."))
                        .font(DS.Font.rowSub).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: DS.Space.s)
                    Button(L("Всё окно")) { set(MiniWindowConfig.whole, isWatch) }.buttonStyle(.graphite(.secondary, size: .compact)).fixedSize()
                        .disabled(area == MiniWindowConfig.whole)
                }
                CropView(image: preview, crop: area, other: config.signal == .changed ? (isWatch ? config.crop : config.watched) : nil, isWatch: isWatch) { set($0, isWatch) }
                    .id(isWatch)
                if config.signal == .changed {
                    Text(config.crop == MiniWindowConfig.whole
                         ? L("В плитке видно то, за чем следите. Другую часть можно обвести в «Показывать».")
                         : L("В плитке видно то, что обведено в «Показывать»."))
                        .font(DS.Font.rowSub).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                hint(model.windows.contains { $0.id == config.windowID } ? L("Снимаю окно…") : L("Этого окна сейчас нет. Выберите другое в списке."))
            }
        } else {
            hint(L("Сначала выберите окно слева."))
        }
    }

    private func set(_ area: CGRect, _ isWatch: Bool) {
        model.update { config in
            // Клетки, которые просили не замечать, считались от прежней области.
            let before = config.watched
            if isWatch { config.watch = area } else { config.crop = area }
            if config.watched != before { config.ignored = [] }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(DS.Font.rowSub).foregroundStyle(.dsMute).multilineTextAlignment(.center).padding(DS.Space.l)
            .frame(maxWidth: .infinity, minHeight: 220).background(Color.dsField, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
    }

    @ViewBuilder private var options: some View {
        if let config = model.config {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                choice(L("Размер в Dock"), config.size, [(.small, L("Малый")), (.medium, L("Средний")), (.large, L("Большой"))]) { value in model.update { $0.size = value } }
                choice(L("Картинка"), config.isSmooth, [(false, L("Экономно")), (true, L("Плавно"))]) { value in model.update { $0.isSmooth = value } }
                choice(L("По клику"), config.click, [(.open, L("К окну")), (.zoom, L("Увеличить"))]) { value in model.update { $0.click = value } }
                choice(L("Плитка краснеет, если картинка"), config.signal, [(.changed, L("Изменилась")), (.frozen, L("Замерла")), (.none, L("Нет"))]) { value in
                    model.update { $0.signal = value }
                }
                if config.signal == .changed {
                    choice(L("Если Dock спрятан"), config.watchesHidden, [(true, L("Метка у края")), (false, L("Ничего"))]) { value in model.update { $0.watchesHidden = value } }
                }
                let isParked = center.isParked(config.id)
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Text(L("Само окно")).font(DS.Font.bodyStrong).foregroundStyle(.dsText)
                    Button(isParked ? L("Вернуть окно на место") : L("Убрать окно с экрана")) { center.togglePark(config.id) }
                        .buttonStyle(.graphite(.secondary, size: .compact))
                    Text(L("Окно переедет на невидимый экран. Вернёт его клик по плитке.")).font(DS.Font.rowSub).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
                }
                Text(L("«Экономно» — один кадр в секунду, «Плавно» — до пятнадцати.")).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            hint(L("Здесь появятся настройки мини-окна."))
        }
    }

    private func choice<Value: Hashable>(_ title: String, _ value: Value, _ options: [(value: Value, title: String)], set: @escaping (Value) -> Void) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text(title).font(DS.Font.bodyStrong).foregroundStyle(.dsText)
            ToolsSegmented(selection: Binding(get: { value }, set: set), options: options)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// Снимок окна с рамкой: углы меняют её, середина — двигает. Пишем, когда отпустили: захват не перестраивается на каждый сдвиг.
private struct CropView: View {
    let image: CGImage
    let crop: CGRect
    /// Вторая рамка: видна, но не двигается.
    var other: CGRect?
    var isWatch = false
    let set: (CGRect) -> Void
    @State private var draft: CGRect?

    var body: some View {
        let aspect = CGFloat(image.width) / CGFloat(max(image.height, 1))
        Image(decorative: image, scale: 2).resizable().aspectRatio(aspect, contentMode: .fit)
            .overlay { GeometryReader { box in frame(box.size) } }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .frame(maxHeight: 380, alignment: .top)
    }

    private func frame(_ size: CGSize) -> some View {
        let now = draft ?? crop
        let rect = CGRect(x: now.minX * size.width, y: now.minY * size.height, width: now.width * size.width, height: now.height * size.height)
        return ZStack(alignment: .topLeading) {
            Path { $0.addRect(CGRect(origin: .zero, size: size)); $0.addRect(rect) }.fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
            if let other {
                Rectangle().strokeBorder(isWatch ? Color.dsAcc : .dsRec, style: StrokeStyle(lineWidth: 2, dash: isWatch ? [] : [5, 4])).opacity(0.7)
                    .frame(width: other.width * size.width, height: other.height * size.height).offset(x: other.minX * size.width, y: other.minY * size.height)
                    .allowsHitTesting(false)
            }
            Rectangle().strokeBorder(tint, style: StrokeStyle(lineWidth: 2, dash: isWatch ? [5, 4] : [])).contentShape(Rectangle())
                .frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
                .gesture(drag { MiniWindowCrop.move(crop, by: CGSize(width: $0.translation.width / size.width, height: $0.translation.height / size.height)) })
            ForEach(MiniWindowCrop.Corner.allCases, id: \.self) { corner in
                let point = CGPoint(x: corner == .topLeft || corner == .bottomLeft ? rect.minX : rect.maxX, y: corner == .topLeft || corner == .topRight ? rect.minY : rect.maxY)
                Circle().fill(tint).frame(width: 12, height: 12).padding(8).contentShape(Rectangle())
                    .position(point)
                    .gesture(drag { MiniWindowCrop.drag(crop, corner, to: CGPoint(x: $0.location.x / size.width, y: $0.location.y / size.height)) })
            }
        }
        .coordinateSpace(name: "crop")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isWatch ? L("Область, за которой следить") : L("Видимая часть окна"))
        .accessibilityValue(L("%lld %% ширины, %lld %% высоты", Int((now.width * 100).rounded()), Int((now.height * 100).rounded())))
    }

    private var tint: Color { isWatch ? .dsRec : .dsAcc }

    private func drag(_ next: @escaping (DragGesture.Value) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("crop")).onChanged { draft = next($0) }.onEnded { set(next($0)); draft = nil }
    }
}

// MARK: - Музыка

private struct MusicEditor: View {
    @ObservedObject var center: DockWidgetsCenter

    var body: some View {
        ListCard {
            ToggleRow(L("Музыка на панели"), subtitle: L("Обложка того, что играет: клик — пауза или продолжить, при наведении — название, перемотка и кнопки"),
                      systemImage: "music.note", isOn: $center.settings.music)
        }
    }
}

// MARK: - Монитор

private struct MonitorEditor: View {
    @ObservedObject var center: DockWidgetsCenter
    @ObservedObject var monitor: MonitorModel

    var body: some View {
        let config = center.settings.monitor
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                HStack(alignment: .top, spacing: DS.Space.l) {
                    choice(L("Краснеет"), \.alert, MonitorConfig.alerts.map { ($0, $0 == 0 ? L("Нет") : L("От %lld %%", $0)) })
                    choice(L("Обновлять"), \.period, MonitorConfig.periods.map { ($0, L("%lld с", $0)) })
                }
                HStack(alignment: .top, spacing: DS.Space.l) {
                    ForEach(MonitorReading.Group.allCases, id: \.self) { group in
                        VStack(alignment: .leading, spacing: DS.Space.s) {
                            GroupLabel(MonitorText.group(group))
                            ForEach(MonitorReading.allCases.filter { $0.group == group && monitor.source?.isAvailable($0) == true }, id: \.self) { row($0, config) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if !center.readings.isEmpty {
                    MonitorTileView(model: monitor, config: config, readings: center.readings,
                                    size: CGSize(width: WidgetLayout.monitor(center.readings, iconSize: 48, isVertical: false), height: 48), isVertical: false, hidesTips: true,
                                    click: {}, edit: {}, remove: {}).allowsHitTesting(false)
                        .padding(10).background(Color.dsPanel, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                }
                Text(L("До шести показаний, на панели они стоят в том порядке, в каком вы их включили. Клик по монитору покажет, кто грузит Mac."))
                    .font(DS.Font.rowSub).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onScreen { center.watchForEditor($0) }
    }

    private func choice<Value: Hashable>(_ title: String, _ path: WritableKeyPath<MonitorConfig, Value>, _ options: [(value: Value, title: String)]) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text(title).font(DS.Font.bodyStrong).foregroundStyle(.dsText)
            ToolsSegmented(selection: Binding(get: { center.settings.monitor[keyPath: path] }, set: { center.settings.monitor[keyPath: path] = $0 }), options: options)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func row(_ reading: MonitorReading, _ config: MonitorConfig) -> some View {
        let number = config.readings.firstIndex(of: reading).map { $0 + 1 }
        let isFull = number == nil && config.readings.count >= MonitorConfig.maxReadings
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button { center.settings.monitor.toggle(reading) } label: {
            HStack(spacing: DS.Space.s) {
                Text(number.map(String.init) ?? "").font(DS.Font.buttonPrimary).foregroundStyle(Color.dsAccInk).frame(width: 22, height: 22)
                    .background(number == nil ? Color.dsField : .dsAcc, in: shape).overlay(shape.strokeBorder(Color.dsLine, lineWidth: 1))
                VStack(alignment: .leading, spacing: 0) {
                    Text(MonitorText.title(reading)).font(DS.Font.bodyStrong).foregroundStyle(.dsText).lineLimit(1)
                    Text(MonitorText.detail(reading)).font(DS.Font.rowSub).foregroundStyle(.dsMute).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: DS.Space.xs)
                Text(monitor.values[reading]?.text ?? "").font(DS.Font.bodyStrong).monospacedDigit().lineLimit(1)
                    .foregroundStyle(config.isHigh(reading, monitor.values[reading]?.fraction) ? Color.dsRec : .dsMute)
            }
            .padding(DS.Space.s)
            .background(Color.dsPanel, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isFull)
        .opacity(isFull ? DS.State.disabledOpacity : 1)
        .accessibilityAddTraits(number == nil ? [] : .isSelected)
    }
}
