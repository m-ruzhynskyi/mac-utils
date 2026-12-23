import CoreGraphics
import Foundation
import MUL10n
import MUPCStatus

/// Где открывать стрим.
package enum DesktopScreenChoice: String, Codable, CaseIterable, Sendable {
    case cursor, builtin, external
    package var title: String {
        switch self {
        case .cursor: return L("Где курсор")
        case .builtin: return L("Встроенный")
        case .external: return L("Внешний")
        }
    }
}

/// Монитор Mac — снимок `NSScreen` (для чистых функций и тестов).
package struct DesktopScreen: Equatable, Sendable {
    package var id: CGDirectDisplayID
    package var name: String
    /// Рамка в точках (координаты AppKit, начало — левый нижний угол основного экрана).
    package var frame: CGRect
    package var scale: CGFloat
    package var isBuiltin: Bool
    /// Родное разрешение панели (режим с `kDisplayModeNativeFlag`); nil — неизвестно.
    package var native: CGSize?

    package init(id: CGDirectDisplayID, name: String, frame: CGRect, scale: CGFloat, isBuiltin: Bool, native: CGSize? = nil) {
        self.id = id; self.name = name; self.frame = frame; self.scale = scale; self.isBuiltin = isBuiltin; self.native = native
    }

    /// Пиксели экрана (точки × масштаб).
    package var pixels: CGSize { CGSize(width: frame.width * scale, height: frame.height * scale) }

    /// Для «по монитору»: родное разрешение панели, как у Moonlight; неизвестно — пиксели экрана.
    package var streamPixels: CGSize { native ?? pixels }

    /// Режим экрана: пиксели и флаги IOKit.
    package struct Mode: Equatable, Sendable {
        package var width: Int, height: Int, flags: UInt32
        package init(width: Int, height: Int, flags: UInt32) { self.width = width; self.height = height; self.flags = flags }
    }

    /// `kDisplayModeNativeFlag` (IOGraphicsTypes.h).
    package static let nativeFlag: UInt32 = 0x0200_0000

    /// Родной режим из списка. Без пометки — nil: самый большой режим бывает буфером HiDPI больше панели
    /// (виртуальные экраны, Sidecar, AirPlay), тогда лучше пиксели экрана.
    package static func native(of modes: [Mode]) -> CGSize? {
        guard let mode = modes.first(where: { $0.flags & nativeFlag != 0 }) else { return nil }
        return CGSize(width: mode.width, height: mode.height)
    }
}

/// Пресет «Рабочего стола ПК» (доска «Рабочий стол ПК»): разрешение — только из списка виртуального экрана ПК
/// или «по монитору» (то из списка, что подходит монитору); режим окна — свой или общий («Окно → Режим»).
package struct DesktopPreset: Codable, Equatable, Identifiable, Sendable {
    package var id: String
    package var name: String
    /// nil — по монитору, где откроется стрим.
    package var resolution: VDDResolution?
    package var fps: Int
    /// Кбит/с; `MoonlightPreset.autoBitrate` (0) — «авто»: считает Moonlight или MU Stream.
    package var bitrate: Int
    /// nil — общий режим из настроек «Окно».
    package var displayMode: MoonlightPreset.DisplayMode?

    package init(id: String, name: String, resolution: VDDResolution?, fps: Int, bitrate: Int, displayMode: MoonlightPreset.DisplayMode? = nil) {
        self.id = id; self.name = name; self.resolution = resolution; self.fps = fps; self.bitrate = bitrate; self.displayMode = displayMode
    }

    /// Как на доске: «Работа» — по монитору, 60, 25 Мбит/с; «Слабый интернет» — 1920×1080, 30, 8, окном;
    /// «Внешний монитор» — 1920×1080, 60, 20, на весь экран. Названия — на языке интерфейса в момент чтения (пока
    /// человек не сохранил свои пресеты).
    package static var defaults: [DesktopPreset] { [
        DesktopPreset(id: "work", name: L("Работа"), resolution: nil, fps: 60, bitrate: MoonlightPreset.autoBitrate),
        DesktopPreset(id: "weak", name: L("Слабый интернет"), resolution: VDDResolution(width: 1920, height: 1080), fps: 30, bitrate: 8000,
                      displayMode: .windowed),
        DesktopPreset(id: "external", name: L("Внешний монитор"), resolution: VDDResolution(width: 1920, height: 1080), fps: 60, bitrate: 20_000,
                      displayMode: .fullscreen),
    ] }

    /// «По монитору · 60 к/с · 25 Мбит/с · на весь экран».
    package func summary(defaultMode: MoonlightPreset.DisplayMode) -> String {
        let size = resolution?.size ?? L("По монитору")
        let modeText0 = Self.modeText(displayMode ?? defaultMode)
        if bitrate == MoonlightPreset.autoBitrate { return L("%@ · %lld к/с · авто · %@", size, fps, modeText0) }
        let mbit = Double(bitrate) / 1000
        let rate = mbit == mbit.rounded() ? String(Int(mbit)) : String(format: "%.1f", mbit).replacingOccurrences(of: ".", with: MUL10n.locale.decimalSeparator ?? ",")
        return L("%@ · %lld к/с · %@ Мбит/с · %@", size, fps, rate, modeText0)
    }

    private static func modeText(_ mode: MoonlightPreset.DisplayMode) -> String {
        switch mode {
        case .fullscreen: L("на весь экран")
        case .borderless: L("без рамки")
        case .windowed: L("окном")
        }
    }
}

/// Выбор монитора и разрешения — чистые функции.
package enum DesktopLayout {
    /// Монитор для стрима. «Внешний», а внешнего нет — встроенный; «Встроенный», а его нет (крышка закрыта) — где курсор.
    package static func pick(_ choice: DesktopScreenChoice, screens: [DesktopScreen], cursor: CGPoint) -> DesktopScreen? {
        guard !screens.isEmpty else { return nil }
        let underCursor = screens.first { $0.frame.contains(cursor) } ?? screens[0]
        switch choice {
        case .cursor: return underCursor
        case .builtin: return screens.first(where: \.isBuiltin) ?? underCursor
        case .external: return screens.first(where: { !$0.isBuiltin }) ?? screens.first(where: \.isBuiltin) ?? underCursor
        }
    }

    /// «На другой монитор»: следующий по порядку после того, где окно сейчас. Один монитор — nil.
    package static func next(after current: DesktopScreen?, screens: [DesktopScreen]) -> DesktopScreen? {
        guard screens.count > 1 else { return nil }
        guard let current, let i = screens.firstIndex(where: { $0.id == current.id }) else { return screens.first }
        return screens[(i + 1) % screens.count]
    }

    /// Монитор, на котором больше всего окна.
    package static func screen(of window: CGRect, screens: [DesktopScreen]) -> DesktopScreen? {
        screens.max { area($0.frame.intersection(window)) < area($1.frame.intersection(window)) }
            .flatMap { area($0.frame.intersection(window)) > 0 ? $0 : nil }
    }

    private static func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }

    /// Разрешение «по монитору» (пока человек не выбрал своё в пресете): точное совпадение с пикселями монитора;
    /// иначе ближайшее по пропорциям, из них — не больше монитора и самое крупное (иначе самое мелкое). Пустой список — nil.
    /// `native` — встроенный стрим: вместо пикселей экрана родное разрешение панели (если известно), как у MU Stream.
    package static func fit(_ list: [VDDResolution], to screen: DesktopScreen?, native: Bool = false) -> VDDResolution? {
        guard !list.isEmpty else { return nil }
        guard let screen else { return list.sorted().first }
        let px = native ? screen.streamPixels : screen.pixels
        if let exact = list.first(where: { CGFloat($0.width) == px.width && CGFloat($0.height) == px.height }) { return exact }
        let aspect = Double(px.width / max(px.height, 1))
        let byAspect = list.min { abs($0.aspect - aspect) < abs($1.aspect - aspect) }!
        let same = list.filter { abs($0.aspect - byAspect.aspect) < 0.01 }
        let fitting = same.filter { CGFloat($0.width) <= px.width && CGFloat($0.height) <= px.height }
        return fitting.sorted().first ?? same.sorted().last
    }

    /// Пресет → параметры Moonlight. Разрешение пресета не из списка ПК — берётся подходящее монитору (без «мыла»);
    /// к/с не выше частоты этого разрешения.
    package static func resolve(_ preset: DesktopPreset, vdd: [VDDResolution], screen: DesktopScreen?,
                                defaultMode: MoonlightPreset.DisplayMode, native: Bool = false) -> MoonlightPreset {
        let list = vdd.isEmpty ? VDDResolution.defaults : vdd
        let res: VDDResolution
        if let wanted = preset.resolution, let inList = list.first(where: { $0.width == wanted.width && $0.height == wanted.height }) {
            res = list.filter { $0.width == wanted.width && $0.height == wanted.height }.max { $0.hz < $1.hz } ?? inList
        } else {
            res = fit(list, to: screen, native: native) ?? list[0]
        }
        return MoonlightPreset(id: preset.id, name: preset.name, width: res.width, height: res.height,
                               fps: min(preset.fps, res.hz), bitrate: preset.bitrate, displayMode: preset.displayMode ?? defaultMode)
    }
}

/// Ключи настроек «Рабочего стола ПК».
package enum PCDesktopPrefs {
    package static let presets = "pcDesktop.presets"
    package static let vddList = "pcDesktop.vddList"
    package static let screen = "pcDesktop.screen"
    package static let mode = "pcDesktop.mode"
    /// Пункт «<имя ПК>» в ⌥Tab (по умолчанию включён).
    package static let switcherItem = "pcDesktop.switcherItem"
    /// «Отключиться» сначала блокирует Windows (по умолчанию включено).
    package static let lockOnDisconnect = "pcDesktop.lockOnDisconnect"
    /// ПК пропал — закрыть зависший стрим (по умолчанию включено).
    package static let closeHung = "pcDesktop.closeHung"
    /// Чем открывать: Moonlight (по умолчанию, как было) или встроенный MU Stream.
    package static let opener = "pcDesktop.opener"
    /// Кодек встроенного стрима: auto, hevc, h264.
    package static let codec = "pcDesktop.codec"
    /// Чёткий цветной текст (4:4:4) во встроенном стриме (по умолчанию выключено).
    package static let yuv444 = "pcDesktop.yuv444"
    /// «Не менять масштаб Mac» во встроенном стриме (по умолчанию выключено); меню MU Stream меняет его же.
    package static let keepScale = "pcDesktop.keepScale"

    package static func opener(in d: UserDefaults = .standard) -> DesktopOpener {
        DesktopOpener(rawValue: d.string(forKey: opener) ?? "") ?? .moonlight
    }

    package static func builtinOptions(in d: UserDefaults = .standard) -> BuiltinOptions {
        BuiltinOptions(codec: BuiltinOptions.Codec(rawValue: d.string(forKey: codec) ?? "") ?? .auto, yuv444: d.bool(forKey: yuv444),
                       keepScale: d.object(forKey: keepScale) as? Bool)
    }

    package static func presets(in d: UserDefaults = .standard) -> [DesktopPreset] {
        guard let data = d.data(forKey: presets), var list = try? JSONDecoder().decode([DesktopPreset].self, from: data), !list.isEmpty else {
            return DesktopPreset.defaults
        }
        // Один раз: до «авто» типовое 25 000 стояло у всех, кто битрейт не трогал. Дальше 25 000 — выбор человека.
        if !d.bool(forKey: autoBitrateMigrated) {
            for i in list.indices where list[i].bitrate == 25_000 { list[i].bitrate = MoonlightPreset.autoBitrate }
            save(list, in: d)
        }
        return list
    }

    package static func save(_ list: [DesktopPreset], in d: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(list) { d.set(data, forKey: presets) }
        d.set(true, forKey: autoBitrateMigrated)
    }

    /// Пресеты уже прошли переход «25 000 → авто».
    package static let autoBitrateMigrated = "pcDesktop.autoBitrateMigrated"

    package static func vdd(in d: UserDefaults = .standard) -> [VDDResolution] {
        let list = VDDSettings.parse(list: d.string(forKey: vddList) ?? "")
        return list.isEmpty ? VDDResolution.defaults : list
    }

    package static func screenChoice(in d: UserDefaults = .standard) -> DesktopScreenChoice {
        DesktopScreenChoice(rawValue: d.string(forKey: screen) ?? "") ?? .cursor
    }

    package static func displayMode(in d: UserDefaults = .standard) -> MoonlightPreset.DisplayMode {
        MoonlightPreset.DisplayMode(rawValue: d.string(forKey: mode) ?? "") ?? .fullscreen
    }

    package static func bool(_ key: String, in d: UserDefaults = .standard) -> Bool { d.object(forKey: key) as? Bool ?? true }
}
