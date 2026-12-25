import AppKit
import MUDesign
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
                                           reset: { center.reset(id) }, ignore: { center.ignorePlace(id) },
                                           park: { center.togglePark(id) },
                                           area: { center.pickArea(id) }, areaShortcut: center.areaShortcut(),
                                           update: { center.update(id, $0) }, removeShortcut: tile.config.isWatching ? center.removeAreaShortcut() : "",
                                           pull: { center.pull(id) }, edit: { center.openEditor(id) }, remove: { center.remove(id) })
                    }
                case .monitor:
                    MonitorTileView(model: center.monitor, config: center.settings.monitor, readings: center.readings, size: size, isVertical: isVertical,
                                    hidesTips: hidesTips, click: { center.click(.monitor, on: display) }, edit: { center.openTab(.monitor) },
                                    remove: { center.settings.monitor.readings = [] })
                case .music:
                    MusicTileView(model: center.music, side: iconSize, hidesTips: hidesTips, click: { center.click(.music, on: display) },
                                  edit: { center.openTab(.music) }, remove: { center.settings.music = false })
                        .frame(width: size.width, height: size.height)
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
    var reset: () -> Void = {}
    var ignore: () -> Void = {}
    var park: () -> Void = {}
    var area: () -> Void = {}
    var areaShortcut = ""
    var update: ((inout MiniWindowConfig) -> Void) -> Void = { _ in }
    var removeShortcut = ""
    let pull: () -> Void
    let edit: () -> Void
    let remove: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        Button(action: click) {
            ZStack {
                Color.dsBg
                MiniWindowPictureView(picture: tile.picture).opacity(isGone ? 0 : [.paused, .stopped].contains(tile.status) ? 0.6 : 1)
                if let symbol { Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle([.paused, .stopped].contains(tile.status) ? Color.dsText : .dsMute) }
            }
            .frame(width: size.width, height: size.height)
            .overlay { if tile.hasDot { Color.dsRec.opacity(0.22) } }
            .overlay(alignment: .bottomTrailing) {
                if tile.isParked, !isGone {
                    Image(systemName: "eye.slash.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(.white).padding(3)
                        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4, style: .continuous)).padding(3)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(tile.hasDot ? Color.dsRec : .dsLine, lineWidth: tile.hasDot ? 3 : 1))
            // Не только цветом: красное различают не все.
            .overlay(alignment: .topTrailing) {
                if tile.hasDot {
                    Image(systemName: "exclamationmark.circle.fill").font(.system(size: 15, weight: .bold)).symbolRenderingMode(.palette)
                        .foregroundStyle(Color.dsPanel, Color.dsRec).background(Circle().fill(Color.dsPanel).padding(-1)).offset(x: 5, y: -5)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("Мини-окно: %@", tile.name))
        .accessibilityValue([MiniWindowText.status(tile.status), tile.isParked ? L("окно убрано с экрана") : nil, tile.hasDot ? L("есть изменения") : nil].compactMap { $0 }.joined(separator: ", "))
        .widgetMenu(isHidden: hidesTips) {
            if tile.hasDot {
                Button(L("Сбросить"), action: reset)
                if !tile.changedPlace.isEmpty { Button(L("Не реагировать на это место"), action: ignore) }
                Divider()
            }
            if !isGone {
                Button(tile.isParked ? L("Вернуть окно на место") : L("Убрать окно с экрана"), action: park)
                Button([L("Выбрать область для слежения"), areaShortcut].filter { !$0.isEmpty }.joined(separator: "  "), action: area)
                Button(L("Вытащить"), action: pull)
            }
            Divider()
            choice(L("Размер в Dock"), \.size, MiniWindowText.sizes)
            choice(L("Картинка"), \.isSmooth, MiniWindowText.speeds)
            choice(L("По клику"), \.click, MiniWindowText.clicks)
            Button(isGone ? L("Выбрать другое окно…") : L("Настроить…"), action: edit)
            Divider()
            Button([L("Убрать с панели"), removeShortcut].filter { !$0.isEmpty }.joined(separator: "  "), action: remove)
        }
    }

    private func choice<Value: Hashable>(_ title: String, _ path: WritableKeyPath<MiniWindowConfig, Value>, _ options: [(value: Value, title: String)]) -> some View {
        Picker(title, selection: Binding(get: { tile.config[keyPath: path] }, set: { value in update { $0[keyPath: path] = value } })) {
            ForEach(options, id: \.value) { Text($0.title).tag($0.value) }
        }
        .pickerStyle(.menu)
    }

    private var isGone: Bool { tile.status.isGone }

    private var symbol: String? {
        switch tile.status {
        case .live: return nil
        case .waiting: return tile.picture.surface == nil ? "macwindow" : nil
        case .paused, .stopped: return "pause.fill"
        case .missing, .concealed: return "macwindow.badge.plus"
        case .ambiguous: return "questionmark"
        case .denied: return "lock.fill"
        }
    }
}

enum MiniWindowText {
    /// Одни и те же в окне виджетов и в меню плитки.
    static var sizes: [(value: MiniWindowConfig.Size, title: String)] { [(.small, L("Малый")), (.medium, L("Средний")), (.large, L("Большой"))] }
    static var speeds: [(value: Bool, title: String)] { [(false, L("Экономно")), (true, L("Плавно"))] }
    static var clicks: [(value: MiniWindowConfig.Click, title: String)] { [(.open, L("К окну")), (.zoom, L("Увеличить"))] }

    static func status(_ status: MiniWindowTile.Status) -> String? {
        switch status {
        case .live, .waiting: return nil
        case .paused: return L("Окно сейчас не видно, показан последний кадр")
        case .stopped: return L("Показ остановлен. Нажмите, чтобы продолжить")
        case .concealed: return L("Окно недоступно")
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
        let isGone = tile.status.isGone
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if !isGone {
                MiniWindowPictureView(picture: tile.picture).frame(width: picture.width, height: picture.height)
                    .background(Color.dsBg).clipShape(shape).overlay(shape.strokeBorder(Color.dsLine, lineWidth: 1))
                    .accessibilityHidden(true)
            }
            HStack(spacing: DS.Space.m) {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text(tile.name).font(DS.Font.bodyStrong).foregroundStyle(.dsText).lineLimit(1).truncationMode(.middle)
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
        let stack = isVertical ? AnyLayout(VStackLayout(spacing: WidgetLayout.monitorSpacing)) : AnyLayout(HStackLayout(spacing: WidgetLayout.monitorSpacing))
        let side = isVertical ? size.width : size.height
        Button(action: click) {
            stack {
                ForEach(WidgetLayout.cells(readings), id: \.self) { cell in
                    let length = WidgetLayout.length(cell, iconSize: side, isVertical: isVertical)
                    Group {
                        switch cell {
                        case .ring(let reading): MonitorRing(reading: reading, value: model.values[reading], isHigh: config.isHigh(reading, model.values[reading]?.fraction), side: side)
                        case .net(let rows): MonitorNet(rows: rows, values: model.values, isNarrow: isVertical)
                        case .text(let reading): MonitorNote(reading: reading, value: model.values[reading], isCentered: isVertical)
                        }
                    }
                    .frame(width: isVertical ? size.width : length, height: isVertical ? length : size.height)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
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

/// Кольцо с числом. Дуга — только у доли от целого; у пинга и температуры целого нет, вокруг них ровная тонкая линия.
struct MonitorRing: View {
    let reading: MonitorReading
    let value: MonitorValue?
    let isHigh: Bool
    /// Размеры — от стороны 48.
    let side: CGFloat

    static let line: CGFloat = 4

    /// Число и мелкий знак при нём. Доли и числа нет («нет связи») — прочерк, словами скажет VoiceOver и список показаний.
    static func label(_ value: MonitorValue?, _ reading: MonitorReading) -> (number: String, sign: String) {
        if let fraction = value?.fraction { return (String(Int((min(max(fraction, 0), 1) * 100).rounded())), value?.isCharging == true ? "⚡" : "%") }
        guard let number = value?.number else { return (value?.text == "…" ? "…" : "—", "") }
        return (String(number), reading == .temperature ? "°" : "")
    }

    var body: some View {
        let scale = side / 48, line = Self.line * scale, label = Self.label(value, reading)
        let hasScale = reading.hasScale
        ZStack {
            Circle().inset(by: (hasScale ? line : 1) / 2 + scale).stroke(Color.dsOff, lineWidth: hasScale ? line : 1)
            if let fraction = value?.fraction, fraction > 0 {
                Circle().inset(by: line / 2 + scale).trim(from: 0, to: min(fraction, 1))
                    .stroke(isHigh ? Color.dsRec : .dsAccLine, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 0) {
                (Text(label.number).font(DS.Font.manrope(14 * scale, .heavy, relativeTo: .caption))
                    + (label.sign == "⚡" ? Text(Image(systemName: "bolt.fill")) : Text(label.sign)).font(DS.Font.manrope(8 * scale, .bold, relativeTo: .caption2)))
                    .monospacedDigit().foregroundStyle(isHigh ? Color.dsRec : .dsText)
                Text(MonitorText.short(reading)).font(DS.Font.manrope(8 * scale, .bold, relativeTo: .caption2)).foregroundStyle(.dsMute)
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            .frame(width: side - 2 * line - 6 * scale)
        }
        .frame(width: side, height: side)
    }
}

/// Сеть: стрелка и скорость, по строке на направление.
struct MonitorNet: View {
    let rows: [MonitorReading]
    let values: [MonitorReading: MonitorValue]
    let isNarrow: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: isNarrow ? 1 : 3) {
            ForEach(rows, id: \.self) { reading in
                HStack(spacing: isNarrow ? 1 : 3) {
                    Text(reading == .download ? "↓" : "↑").foregroundStyle(.dsMute)
                    Text(values[reading]?.text ?? "—").foregroundStyle(.dsText).monospacedDigit().minimumScaleFactor(0.7)
                }
                .font(DS.Font.manrope(isNarrow ? 9 : 11, .heavy, relativeTo: .caption2)).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isNarrow ? .center : .leading)
    }
}

/// Показание словами: в кольцо не поместится.
struct MonitorNote: View {
    let reading: MonitorReading
    let value: MonitorValue?
    let isCentered: Bool

    var body: some View {
        VStack(alignment: isCentered ? .center : .leading, spacing: 1) {
            Text(value?.text ?? "—").font(DS.Font.manrope(11, .heavy, relativeTo: .caption2)).monospacedDigit().foregroundStyle(.dsText)
            Text(MonitorText.short(reading)).font(DS.Font.manrope(8, .bold, relativeTo: .caption2)).foregroundStyle(.dsMute)
        }
        .lineLimit(1).minimumScaleFactor(0.6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isCentered ? .center : .leading)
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
        case .cpu: return L("ЦП")
        case .memory: return L("ОЗУ")
        case .gpu: return "GPU"
        case .compressed: return L("Сжато")
        case .top: return L("Грузит")
        case .temperature: return L("Чип")
        case .uptime: return L("Работает")
        case .download: return L("Приём")
        case .internetPing: return L("пинг мс")
        case .pcPing: return L("ПК мс")
        case .pcPower: return L("ИБП")
        case .battery: return L("Заряд")
        case .thermal, .disk, .upload: return title(reading)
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
