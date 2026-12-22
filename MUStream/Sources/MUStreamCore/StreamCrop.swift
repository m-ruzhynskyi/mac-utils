import CoreGraphics
import Foundation

/// Область потоку, яку показати (етап 0: лише вікно програми на ПК). Рядок дає утиліта `win-window-area` на ПК:
/// `MU-AREA x=640 y=120 w=1280 h=900 screen=2560x1664 monitor=1`, її JSON (`{"area":{…},"screen":{…}}`) або просто
/// `640,120,1280,900` (і `2560x1664` після). Числа — фізичні пікселі екрана ПК; екран ПК іншого розміру, ніж потік
/// (Sunshine масштабує, а за інших пропорцій додає чорні смуги), — область перераховується в пікселі потоку.
public enum StreamCrop {
    public enum Failure: Error, Equatable, Sendable {
        /// Немає чотирьох чисел області.
        case noArea
        /// Ширина чи висота нульова, або область цілком поза екраном.
        case empty
        /// Розмір екрана нульовий.
        case badScreen
    }

    /// Найменша область, яку має сенс показувати (менше — помилкова вставка).
    public static let minSide: CGFloat = 16

    public static func parse(_ text: String, stream: CGSize) -> Result<CGRect, Failure> {
        let fields = json(text) ?? keyed(text) ?? plain(text)
        guard let area = fields?.area else { return .failure(.noArea) }
        let screen = fields?.screen ?? stream
        guard screen.width > 0, screen.height > 0, stream.width > 0, stream.height > 0 else { return .failure(.badScreen) }
        // Як Sunshine: один масштаб на обидві осі, решта — чорні смуги порівну з боків.
        let scale = min(stream.width / screen.width, stream.height / screen.height)
        let left = (stream.width - screen.width * scale) / 2, top = (stream.height - screen.height * scale) / 2
        let onScreen = area.intersection(CGRect(origin: .zero, size: screen))
        guard !onScreen.isNull else { return .failure(.empty) }
        let scaled = CGRect(x: left + onScreen.minX * scale, y: top + onScreen.minY * scale, width: onScreen.width * scale, height: onScreen.height * scale)
        guard let rect = clamp(scaled, stream: stream) else { return .failure(.empty) }
        return .success(rect)
    }

    /// Звичайний розмір області на Mac, у точках: як та сама програма в RDP чи поруч зі своїми вікнами. Один піксель ПК за
    /// масштабу Windows 100 % — одна точка Mac (на Retina це 2×2 її пікселі), за 150 % — дві третини. `area` — область у
    /// пікселях потоку; масштаб дає утиліта (`scale=150`), без нього — 100 %.
    public static func naturalSize(_ text: String, area: CGRect, stream: CGSize) -> CGSize {
        let fields = json(text) ?? keyed(text) ?? plain(text)
        let screen = fields?.screen ?? stream
        guard screen.width > 0, screen.height > 0, stream.width > 0, stream.height > 0 else { return area.size }
        let streamPerPixel = min(stream.width / screen.width, stream.height / screen.height)
        let percent = fields?.scale.flatMap { (50...500).contains($0) ? $0 : nil } ?? 100
        let points = 1 / streamPerPixel / (percent / 100)
        return CGSize(width: area.width * points, height: area.height * points)
    }

    /// Цілі пікселі (назовні: край вікна не зрізається), у межах потоку, не менше `minSide`. Інакше — nil.
    public static func clamp(_ rect: CGRect, stream: CGSize) -> CGRect? {
        guard rect.width.isFinite, rect.height.isFinite, rect.width > 0, rect.height > 0 else { return nil }
        let whole = CGRect(origin: .zero, size: stream)
        let outward = CGRect(x: rect.minX.rounded(.down), y: rect.minY.rounded(.down), width: 0, height: 0)
            .union(CGRect(x: rect.maxX.rounded(.up), y: rect.maxY.rounded(.up), width: 0, height: 0))
        let part = outward.intersection(whole)
        guard !part.isNull, part.width >= minSide, part.height >= minSide else { return nil }
        return part
    }

    /// Рядок для поля вводу: те саме, що дає утиліта (без монітора).
    public static func text(_ rect: CGRect, stream: CGSize) -> String {
        "MU-AREA x=\(Int(rect.minX)) y=\(Int(rect.minY)) w=\(Int(rect.width)) h=\(Int(rect.height)) screen=\(Int(stream.width))x\(Int(stream.height))"
    }

    // MARK: Формати

    private typealias Fields = (area: CGRect?, screen: CGSize?, scale: CGFloat?)

    /// `{"area":{"x":…,"y":…,"width":…,"height":…},"screen":{"width":…,"height":…}}` — і всередині довшого тексту.
    private static func json(_ text: String) -> Fields? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let object = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any],
              let area = object["area"] as? [String: Any] else { return nil }
        func number(_ dict: [String: Any]?, _ key: String) -> CGFloat? { (dict?[key] as? NSNumber).map { CGFloat(truncating: $0) } }
        guard let x = number(area, "x"), let y = number(area, "y"), let w = number(area, "width"), let h = number(area, "height") else {
            return (nil, nil, nil)
        }
        let screen = object["screen"] as? [String: Any]
        let size = number(screen, "width").flatMap { w in number(screen, "height").map { CGSize(width: w, height: $0) } }
        return (CGRect(x: x, y: y, width: w, height: h), size, number(object, "scale"))
    }

    /// `x=… y=… w=… h=… screen=WxH` у будь-якому порядку (`MU-AREA` і `monitor=` не заважають).
    private static func keyed(_ text: String) -> Fields? {
        var values: [String: Double] = [:]
        var screen: CGSize?
        for token in text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "," || $0 == ";" }) {
            let pair = token.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let key = pair[0].lowercased(), value = String(pair[1])
            if key == "screen" { screen = size(value) } else if let number = Double(value) { values[key] = number }
        }
        guard let x = values["x"], let y = values["y"], let w = values["w"] ?? values["width"], let h = values["h"] ?? values["height"] else {
            return values.isEmpty && screen == nil ? nil : (nil, screen, nil)
        }
        return (CGRect(x: x, y: y, width: w, height: h), screen, values["scale"].map { CGFloat($0) })
    }

    /// `640,120,1280,900` чи `640 120 1280 900`, далі за бажанням `2560x1664`.
    private static func plain(_ text: String) -> Fields? {
        let tokens = text.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" || $0 == "\n" || $0 == ";" }).map(String.init)
        let numbers = tokens.compactMap(Double.init)
        guard numbers.count >= 4 else { return nil }
        let screen = tokens.lazy.compactMap(size).first
        return (CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]), screen, nil)
    }

    /// `2560x1664` чи `2560×1664`.
    private static func size(_ text: String) -> CGSize? {
        let parts = text.lowercased().split(whereSeparator: { $0 == "x" || $0 == "×" })
        guard parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]), w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }
}
