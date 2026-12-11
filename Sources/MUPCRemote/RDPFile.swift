import Foundation

/// Пресет экрана RDP для «Подключиться» (этап ③). Сохраняется по id ПК (`PCRemoteModel`), строка — `rawValue`.
package enum RDPPreset: String, CaseIterable, Identifiable, Sendable {
    /// Весь экран, разрешение по экрану Mac (Retina — масштаб 200 %), звук на Mac.
    case fullRetina
    /// Окно 1600×1000, масштабируется вместе с окном.
    case window1600
    /// Экономный: окно 1600×1000, без звука, 16 бит, без обоев и анимаций; тип связи «медленная» —
    /// Windows App тогда сам ограничивает частоту кадров (около 30 к/с; задать её прямо в .rdp нельзя).
    case economy

    package var id: String { rawValue }

    package var title: String {
        switch self {
        case .fullRetina: return L("Весь экран Retina")
        case .window1600: return L("Окно 1600×1000")
        case .economy: return L("Экономный")
        }
    }

    package var subtitle: String {
        switch self {
        case .fullRetina: return L("Во весь экран Mac, чёткий текст, звук на Mac")
        case .window1600: return L("Окно рядом с программами Mac")
        case .economy: return L("Без звука, около 30 к/с — для слабой сети")
        }
    }

    /// Строки .rdp, свои для пресета.
    var lines: [String] {
        switch self {
        case .fullRetina:
            return ["screen mode id:i:2", "use multimon:i:0", "dynamic resolution:i:1", "smart sizing:i:0",
                    "desktopscalefactor:i:200", "session bpp:i:32", "audiomode:i:0",
                    "connection type:i:7", "networkautodetect:i:1", "bandwidthautodetect:i:1"]
        case .window1600:
            return ["screen mode id:i:1", "use multimon:i:0", "desktopwidth:i:1600", "desktopheight:i:1000",
                    "dynamic resolution:i:0", "smart sizing:i:1", "session bpp:i:32", "audiomode:i:0",
                    "connection type:i:7", "networkautodetect:i:1", "bandwidthautodetect:i:1"]
        case .economy:
            return ["screen mode id:i:1", "use multimon:i:0", "desktopwidth:i:1600", "desktopheight:i:1000",
                    "dynamic resolution:i:0", "smart sizing:i:1", "session bpp:i:16", "audiomode:i:2",
                    "connection type:i:2", "networkautodetect:i:0", "bandwidthautodetect:i:0",
                    "disable wallpaper:i:1", "disable full window drag:i:1", "disable menu anims:i:1",
                    "allow font smoothing:i:0", "allow desktop composition:i:0"]
        }
    }
}

/// Файл `.rdp` для Windows App: адрес ПК и пресет. Без `rdp://` — ссылки Windows App поддерживает лишь как устаревшие.
package enum RDPFile {
    /// Адрес ПК годится в `full address`: имя, IPv4 или IPv6 в скобках, порт через двоеточие. Никаких пробелов и
    /// переводов строки — иначе в файл попала бы чужая настройка.
    package static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253 else { return false }
        return host.unicodeScalars.allSatisfy { s in
            (s.isASCII && (CharacterSet.alphanumerics.contains(s) || ".-_:[]%".unicodeScalars.contains(s)))
        }
    }

    /// Текст файла. nil — адрес не годится.
    package static func text(host: String, preset: RDPPreset) -> String? {
        guard isValidHost(host) else { return nil }
        let common = ["full address:s:\(host)", "redirectclipboard:i:1", "autoreconnection enabled:i:1",
                      "audiocapturemode:i:0", "redirectprinters:i:0", "redirectsmartcards:i:0", "drivestoredirect:s:"]
        return (common + preset.lines).joined(separator: "\r\n") + "\r\n"
    }

    /// Имя файла: имя ПК без символов, недопустимых в имени файла; Windows App показывает его как имя подключения.
    /// `suffix` (id ПК) — когда у двух ПК одно имя: «Мини-ПК (pc-2).rdp».
    package static func fileName(for name: String, suffix: String? = nil) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t").union(.controlCharacters)
        let cleaned = String(name.unicodeScalars.filter { !bad.contains($0) }.map(Character.init))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleaned.isEmpty || cleaned.hasPrefix(".") ? "PC" : String(cleaned.prefix(60))
        let tail = suffix.map { String($0.unicodeScalars.filter { !bad.contains($0) }.map(Character.init).prefix(40)) } ?? ""
        return tail.isEmpty ? base + ".rdp" : base + " (" + tail + ").rdp"
    }
}
