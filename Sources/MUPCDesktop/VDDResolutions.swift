import Foundation

/// Разрешение виртуального экрана ПК (Virtual Display Driver by MTT): только такие Sunshine отдаёт без «мыла».
package struct VDDResolution: Codable, Equatable, Hashable, Sendable, Comparable {
    package var width: Int
    package var height: Int
    /// Частота, Гц.
    package var hz: Int

    package init(width: Int, height: Int, hz: Int = 60) { self.width = width; self.height = height; self.hz = hz }

    /// «2560×1664», с частотой — «2560×1664 @ 60».
    package var size: String { "\(width)×\(height)" }
    package var title: String { "\(size) @ \(hz)" }
    package var aspect: Double { Double(width) / Double(max(height, 1)) }

    package static func < (a: VDDResolution, b: VDDResolution) -> Bool {
        (a.width * a.height, a.hz) > (b.width * b.height, b.hz)
    }

    package static let widthRange = 320...16_384
    package static let heightRange = 240...16_384
    package static let hzRange = 10...500

    /// Как сейчас на ПК пользователя: 2560×1664 и 1920×1080 при 60 Гц.
    package static let defaults = [VDDResolution(width: 2560, height: 1664), VDDResolution(width: 1920, height: 1080)]
}

/// `C:\VirtualDisplayDriver\vdd_settings.xml` и список, введённый вручную. Чистые функции: пригодятся MU Link.
package enum VDDSettings {
    /// Разрешения из xml: `<resolution><width>…</width><height>…</height><refresh_rate>…</refresh_rate></resolution>`.
    /// Без своей частоты у разрешения — частоты из `<global><g_refresh_rate>` (каждая), иначе 60.
    /// Повторы убираются, порядок — от большего к меньшему. Битый xml — пусто.
    package static func parse(xml: Data) -> [VDDResolution] {
        let reader = Reader()
        let parser = XMLParser(data: xml)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { return [] }
        let global = reader.globalRates.isEmpty ? [60] : reader.globalRates
        var out: [VDDResolution] = []
        // Те же пределы, что у списка вручную: xml придёт и с ПК (MU Link).
        for r in reader.resolutions where VDDResolution.widthRange.contains(r.width) && VDDResolution.heightRange.contains(r.height) {
            for hz in (r.hz.map { [$0] } ?? global) where VDDResolution.hzRange.contains(hz) {
                let res = VDDResolution(width: r.width, height: r.height, hz: hz)
                if !out.contains(res) { out.append(res) }
            }
        }
        return out.sorted()
    }

    /// Список вручную: «2560x1664, 1920×1080 @ 60; 3840x2160@30». Без частоты — 60. Негодное пропускается.
    package static func parse(list: String) -> [VDDResolution] {
        var out: [VDDResolution] = []
        let items = list.split(whereSeparator: { ",;\n".contains($0) })
        for item in items {
            let parts = item.lowercased().replacingOccurrences(of: "×", with: "x").replacingOccurrences(of: " ", with: "")
                .split(separator: "@", maxSplits: 1)
            let dims = parts.first?.split(separator: "x") ?? []
            guard dims.count == 2, let w = Int(dims[0]), let h = Int(dims[1]),
                  VDDResolution.widthRange.contains(w), VDDResolution.heightRange.contains(h) else { continue }
            let hz = parts.count > 1 ? Int(parts[1].replacingOccurrences(of: "hz", with: "").replacingOccurrences(of: "гц", with: "")) ?? 60 : 60  // l10n: data — разбор ввода «гц»
            let res = VDDResolution(width: w, height: h, hz: VDDResolution.hzRange.contains(hz) ? hz : 60)
            if !out.contains(res) { out.append(res) }
        }
        return out
    }

    /// Обратно в строку для поля настроек.
    package static func format(_ list: [VDDResolution]) -> String {
        list.map { "\($0.width)x\($0.height)@\($0.hz)" }.joined(separator: ", ")
    }

    private final class Reader: NSObject, XMLParserDelegate {
        struct Partial { var width = 0; var height = 0; var hz: Int? }
        var resolutions: [Partial] = []
        var globalRates: [Int] = []
        private var current: Partial?
        private var path: [String] = []
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            path.append(name.lowercased())
            text = ""
            if name.lowercased() == "resolution" { current = Partial() }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let key = name.lowercased()
            let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
            if current != nil {
                switch key {
                case "width": current?.width = value ?? 0
                case "height": current?.height = value ?? 0
                case "refresh_rate", "refreshrate", "hz": current?.hz = value
                case "resolution": if let c = current { resolutions.append(c) }; current = nil
                default: break
                }
            } else if key == "g_refresh_rate", path.contains("global"), let value {
                globalRates.append(value)
            }
            text = ""
            if !path.isEmpty { path.removeLast() }
        }
    }

    /// Пример `vdd_settings.xml` (как у VDD 25.7.23 у пользователя) — для самопроверки и тестов.
    package static let sampleXML = """
    <?xml version="1.0" encoding="utf-8"?>
    <vdd_settings>
      <monitors><count>1</count></monitors>
      <gpu><friendlyname>default</friendlyname></gpu>
      <global>
        <g_refresh_rate>60</g_refresh_rate>
      </global>
      <resolutions>
        <resolution><width>2560</width><height>1664</height><refresh_rate>60</refresh_rate></resolution>
        <resolution><width>1920</width><height>1080</height><refresh_rate>60</refresh_rate></resolution>
      </resolutions>
    </vdd_settings>
    """
}
