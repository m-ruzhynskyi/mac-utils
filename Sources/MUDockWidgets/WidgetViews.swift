import AppKit
import MUDesign
import MUDock
import SwiftUI

/// Последний кадр плитки; SwiftUI на каждый кадр не перерисовывается.
struct MiniWindowPictureView: NSViewRepresentable {
    let picture: MiniWindowPicture

    func makeNSView(context: Context) -> NSView {
        let view = PassiveView()
        view.wantsLayer = true
        view.layer?.contentsGravity = .resizeAspect
        picture.attach(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { picture.attach(view) }

    /// Клики забирает кнопка под картинкой.
    private final class PassiveView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Виджеты одной панели.
struct WidgetStripView: View {
    @ObservedObject var center: DockWidgetsCenter
    let layout: WidgetLayout
    let display: CGDirectDisplayID
    let iconSize: CGFloat
    let isVertical: Bool
    let hasTrash: Bool
    let hidesTips: Bool

    var body: some View {
        let stack = isVertical ? AnyLayout(VStackLayout(spacing: WidgetLayout.spacing)) : AnyLayout(HStackLayout(spacing: WidgetLayout.spacing))
        stack {
            divider
            ForEach(layout.places, id: \.element) { place in
                let size = isVertical ? CGSize(width: iconSize, height: place.length) : CGSize(width: place.length, height: iconSize)
                switch place.element {
                case .tile(let id):
                    if let tile = center.tiles[id] {
                        MiniWindowTileView(tile: tile, size: size, hidesTips: hidesTips, click: { center.click(place.element, on: display) },
                                           pull: { center.pull(id) }, edit: { center.openEditor(id) }, remove: { center.remove(id) })
                    }
                case .monitor:
                    MonitorTileView(model: center.monitor, config: center.settings.monitor, readings: center.readings, size: size, isVertical: isVertical,
                                    hidesTips: hidesTips, click: { center.click(.monitor, on: display) }, edit: { center.openEditor(nil) },
                                    remove: { center.settings.monitor.readings = [] })
                }
            }
            if hasTrash { divider }
        }
        // Место под точки, как у программ: плитки стоят вровень со значками.
        .padding(.bottom, isVertical ? 0 : DockMetrics.dots)
        .frame(width: isVertical ? nil : layout.length, height: isVertical ? layout.length : nil)
    }

    private var divider: some View {
        Rectangle().fill(Color.dsLine).frame(width: isVertical ? iconSize * 0.7 : WidgetLayout.divider, height: isVertical ? WidgetLayout.divider : iconSize * 0.8)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Меню — отдельное окно системы: во время трансляции его увидели бы зрители.
    @ViewBuilder
    func widgetMenu(isHidden: Bool, @ViewBuilder _ items: () -> some View) -> some View {
        if isHidden { self } else { contextMenu(menuItems: items) }
    }
}

struct MiniWindowTileView: View {
    @ObservedObject var tile: MiniWindowTile
    let size: CGSize
    let hidesTips: Bool
    let click: () -> Void
    let pull: () -> Void
    let edit: () -> Void
    let remove: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        Button(action: click) {
            ZStack {
                Color.dsBg
                MiniWindowPictureView(picture: tile.picture).opacity(isGone ? 0 : tile.status == .paused ? 0.6 : 1)
                if let symbol { Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(tile.status == .paused ? Color.dsText : .dsMute) }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.dsLine, lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if tile.hasDot { Circle().fill(Color.dsRec).frame(width: 9, height: 9).overlay(Circle().strokeBorder(Color.dsPanel, lineWidth: 1)).padding(3) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("Мини-окно: %@", tile.config.name))
        .accessibilityValue([MiniWindowText.status(tile.status), tile.hasDot ? L("есть сигнал") : nil].compactMap { $0 }.joined(separator: ", "))
        .widgetMenu(isHidden: hidesTips) {
            if !isGone { Button(L("Вытащить"), action: pull) }
            Button(isGone ? L("Выбрать другое окно…") : L("Настроить…"), action: edit)
            Divider()
            Button(L("Убрать с панели"), action: remove)
        }
    }

    private var isGone: Bool { [.missing, .ambiguous, .denied].contains(tile.status) }

    private var symbol: String? {
        switch tile.status {
        case .live: return nil
        case .waiting: return tile.picture.surface == nil ? "macwindow" : nil
        case .paused: return "pause.fill"
        case .missing: return "macwindow.badge.plus"
        case .ambiguous: return "questionmark"
        case .denied: return "lock.fill"
        }
    }
}

enum MiniWindowText {
    static func status(_ status: MiniWindowTile.Status) -> String? {
        switch status {
        case .live, .waiting: return nil
        case .paused: return L("Окно сейчас не видно, показан последний кадр")
        case .missing: return L("Окно закрыто")
        case .ambiguous: return L("Подходят несколько окон")
        case .denied: return L("Нет разрешения «Запись экрана»")
        }
    }
}

/// Крупная картинка у панели (W4).
struct MiniWindowCardView: View {
    @ObservedObject var tile: MiniWindowTile
    let picture: CGSize
    let pull: () -> Void
    let choose: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        let isGone = [.missing, .ambiguous, .denied].contains(tile.status)
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if !isGone {
                MiniWindowPictureView(picture: tile.picture).frame(width: picture.width, height: picture.height)
                    .background(Color.dsBg).clipShape(shape).overlay(shape.strokeBorder(Color.dsLine, lineWidth: 1))
                    .accessibilityHidden(true)
            }
            HStack(spacing: DS.Space.m) {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text(tile.config.name).font(DS.Font.bodyStrong).foregroundStyle(.dsText).lineLimit(1).truncationMode(.middle)
                    Text(MiniWindowText.status(tile.status) ?? tile.config.appName).font(DS.Font.rowSub).foregroundStyle(.dsMute).lineLimit(2)
                }
                Spacer(minLength: 0)
                Button(isGone ? L("Выбрать другое") : L("Вытащить"), action: isGone ? choose : pull).buttonStyle(.graphite(.secondary, size: .compact)).fixedSize()
            }
            .frame(width: max(isGone ? 304 : picture.width, 220))
        }
        .widgetCard()
    }
}

struct MonitorCardView: View {
    @ObservedObject var model: MonitorModel
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(L("Кто грузит Mac")).font(DS.Font.rowSub).foregroundStyle(.dsMute).accessibilityAddTraits(.isHeader)
            ForEach(Array(model.top.prefix(3).enumerated()), id: \.offset) { _, app in
                HStack {
                    Text(app.name).font(DS.Font.bodyStrong).foregroundStyle(.dsText).lineLimit(1)
                    Spacer(minLength: DS.Space.m)
                    Text(app.load).font(DS.Font.bodyStrong).monospacedDigit().foregroundStyle(.dsText)
                }
                .accessibilityElement(children: .combine)
            }
            if model.top.isEmpty { Text(L("Считаю…")).font(DS.Font.rowSub).foregroundStyle(.dsMute) }
            Button(L("Диспетчер задач"), action: open).buttonStyle(.graphite(.secondary, size: .compact))
        }
        .frame(width: 220, alignment: .leading)
        // Высота постоянная: список приходит через миг после открытия.
        .frame(minHeight: 150, alignment: .top)
        .widgetCard()
    }
}

extension View {
    func widgetCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.floating, style: .continuous)
        return padding(DockPickerLayout.padding).background(Color.dsPanel, in: shape).overlay(shape.strokeBorder(Color.dsLine, lineWidth: 1)).fixedSize()
    }
}

struct MonitorTileView: View {
    @ObservedObject var model: MonitorModel
    let config: MonitorConfig
    let readings: [MonitorReading]
    let size: CGSize
    let isVertical: Bool
    let hidesTips: Bool
    let click: () -> Void
    let edit: () -> Void
    let remove: () -> Void

    var body: some View {
        let stack = isVertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: WidgetLayout.monitorSpacing))
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        Button(action: click) {
            stack {
                ForEach(readings, id: \.self) { reading in
                    let length = WidgetLayout.cell(reading, isVertical: isVertical)
                    MonitorCell(reading: reading, value: model.values[reading], history: model.history[reading] ?? [], config: config, isCentered: isVertical)
                        .frame(width: isVertical ? size.width - 4 : length, height: isVertical ? length : size.height)
                }
            }
            .padding(isVertical ? .vertical : .horizontal, WidgetLayout.monitorPadding)
            .frame(width: size.width, height: size.height)
            .background(Color.dsField, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Монитор"))
        .accessibilityValue(readings.map { MonitorText.title($0) + " " + (model.values[$0]?.text ?? "—") }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .widgetMenu(isHidden: hidesTips) {
            Button(L("Настроить…"), action: edit)
            Divider()
            Button(L("Убрать с панели"), action: remove)
        }
    }
}

struct MonitorCell: View {
    let reading: MonitorReading
    let value: MonitorValue?
    let history: [Double]
    let config: MonitorConfig
    var isCentered = false

    var body: some View {
        let isHigh = config.isHigh(reading, value?.fraction)
        VStack(alignment: isCentered ? .center : .leading, spacing: 0) {
            Text(MonitorText.short(reading)).font(DS.Font.manrope(9, .semibold, relativeTo: .caption2)).foregroundStyle(.dsMute).lineLimit(1).minimumScaleFactor(0.7)
            Text(value?.text ?? "—").font(DS.Font.manrope(12, .heavy, relativeTo: .caption)).monospacedDigit()
                .foregroundStyle(isHigh ? Color.dsRec : .dsText).lineLimit(1).minimumScaleFactor(0.6)
            switch config.style {
            case .numbers: EmptyView()
            // У температуры или скорости доли нет — и полоски нет.
            case .bars: if let fraction = value?.fraction { MonitorBar(value: fraction, isHigh: isHigh).frame(height: 3).padding(.top, 2) }
            case .graph: if history.count > 1 { MonitorLine(values: history, top: value?.fraction == nil ? nil : 1).stroke(isHigh ? Color.dsRec : .dsAccLine, lineWidth: 1).frame(height: 9).padding(.top, 1) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isCentered ? .center : .leading)
    }
}

struct MonitorBar: View {
    let value: Double
    let isHigh: Bool

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.dsOff)
                Capsule().fill(isHigh ? Color.dsRec : .dsAccLine).frame(width: box.size.width * min(max(value, 0), 1))
            }
        }
    }
}

struct MonitorLine: Shape {
    let values: [Double]
    /// Верх шкалы; nil — наибольшее из показанного.
    let top: Double?

    func path(in rect: CGRect) -> Path {
        let most = max(top ?? values.max() ?? 1, 0.0001)
        return Path { path in
            for (index, value) in values.enumerated() {
                let point = CGPoint(x: rect.minX + rect.width * CGFloat(index) / CGFloat(max(values.count - 1, 1)), y: rect.maxY - rect.height * min(max(value / most, 0), 1))
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
    }
}

enum MonitorText {
    static func title(_ reading: MonitorReading) -> String {
        switch reading {
        case .cpu: return L("Процессор")
        case .memory: return L("Память")
        case .gpu: return L("Видеокарта")
        case .compressed: return L("Сжатая память")
        case .top: return L("Кто грузит")
        case .battery: return L("Батарея")
        case .thermal: return L("Нагрев")
        case .temperature: return L("Температура")
        case .disk: return L("Диск")
        case .uptime: return L("Время работы")
        case .download: return L("Загрузка")
        case .upload: return L("Отдача")
        case .internetPing: return L("Пинг интернета")
        case .pcPing: return L("Пинг до ПК")
        case .pcPower: return L("ИБП ПК")
        }
    }

    /// Подпись на панели: места мало.
    static func short(_ reading: MonitorReading) -> String {
        switch reading {
        case .cpu: return "CPU"
        case .memory: return "RAM"
        case .gpu: return "GPU"
        case .compressed: return L("Сжато")
        case .top: return L("Грузит")
        case .temperature: return L("Чип")
        case .uptime: return L("Работает")
        case .download: return L("Приём")
        case .internetPing: return L("Пинг")
        case .pcPing: return L("ПК")
        case .pcPower: return L("ИБП")
        case .battery, .thermal, .disk, .upload: return title(reading)
        }
    }

    static func detail(_ reading: MonitorReading) -> String {
        switch reading {
        case .cpu: return L("Все ядра вместе")
        case .memory: return L("Занято из общего объёма")
        case .gpu: return L("Насколько занята графика")
        case .compressed: return L("Растёт, когда памяти не хватает")
        case .top: return L("Самая тяжёлая программа")
        case .battery: return L("Заряд и зарядка")
        case .thermal: return L("Норма, повышенный, высокий")
        case .temperature: return L("Градусы процессора")
        case .disk: return L("Сколько свободно")
        case .uptime: return L("С последней перезагрузки")
        case .download: return L("Скорость приёма")
        case .upload: return L("Скорость отправки")
        case .internetPing: return L("Раз в 10 с подключается к 1.1.1.1")
        case .pcPing: return L("Есть ли связь и насколько быстрая")
        case .pcPower: return L("Питание от сети или батареи")
        }
    }

    static func group(_ group: MonitorReading.Group) -> String {
        switch group {
        case .load: return L("Нагрузка")
        case .hardware: return L("Железо")
        case .network: return L("Сеть и Windows-ПК")
        }
    }
}
