import Foundation
import MUL10n

/// Пресет подключения Moonlight: разрешение, к/с, битрейт и (необязательно) режим окна.
package struct MoonlightPreset: Codable, Equatable, Identifiable, Sendable {
    package enum DisplayMode: String, Codable, CaseIterable, Sendable {
        case windowed, fullscreen, borderless
        package var title: String {
            switch self {
            case .windowed: return L("Окно")
            case .fullscreen: return L("Весь экран")
            case .borderless: return L("Без рамки")
            }
        }
    }

    package var id: String
    package var name: String
    package var width: Int
    package var height: Int
    package var fps: Int
    /// Кбит/с, как в Moonlight (`--bitrate`).
    package var bitrate: Int
    /// nil — как в настройках Moonlight (флаг не передаётся).
    package var displayMode: DisplayMode?

    package init(id: String, name: String, width: Int, height: Int, fps: Int, bitrate: Int, displayMode: DisplayMode? = nil) {
        self.id = id; self.name = name; self.width = width; self.height = height; self.fps = fps; self.bitrate = bitrate
        self.displayMode = displayMode
    }

    /// Битрейт «авто»: Moonlight и MU Stream считают его сами (по разрешению, к/с и 4:4:4); `--bitrate` не передаётся.
    package static let autoBitrate = 0

    /// «2560×1664 · 60 к/с · 25 Мбит/с»; дробная часть — по языку интерфейса.
    package var summary: String {
        if bitrate == Self.autoBitrate { return L("%@×%@ · %@ к/с · авто", String(width), String(height), String(fps)) }
        let mbit = Double(bitrate) / 1000
        let rate = mbit == mbit.rounded() ? String(Int(mbit))
            : String(format: "%.1f", mbit).replacingOccurrences(of: ".", with: MUL10n.locale.decimalSeparator ?? ",")
        // Числа — строками: `%lld` по локали получил бы разделитель тысяч («2 560»).
        return L("%@×%@ · %@ к/с · %@ Мбит/с", String(width), String(height), String(fps), rate)
    }

    package var isValid: Bool {
        (320...16_384).contains(width) && (240...16_384).contains(height) && (10...240).contains(fps) && (bitrate == Self.autoBitrate || (500...500_000).contains(bitrate))
    }

    package static let workID = "work", weakID = "weak", customID = "custom"

    /// «Работа» — из текущих настроек Moonlight (иначе 2560×1664, 60, 25 000).
    package static func work(read: MoonlightPrefs.Reader = MoonlightPrefs.system) -> MoonlightPreset {
        let s = MoonlightPrefs.stream(read: read)
        return MoonlightPreset(id: workID, name: L("Работа"), width: s?.width ?? 2560, height: s?.height ?? 1664,
                               fps: s?.fps ?? 60, bitrate: s?.bitrate ?? 25_000)
    }

    package static var weak: MoonlightPreset { MoonlightPreset(id: weakID, name: L("Слабый интернет"), width: 1920, height: 1080, fps: 30, bitrate: 8000) }

    package static var customDefault: MoonlightPreset { MoonlightPreset(id: customID, name: L("Свой"), width: 1920, height: 1080, fps: 60, bitrate: 15_000) }
}

/// Команда «Подключить»: `open -a Moonlight --args stream "<хост>" "Desktop" --resolution WxH --fps N --bitrate K …`.
/// Только собирает аргументы: запускает приложение (по кнопке), тесты и самопроверка — нет.
package enum MoonlightCommand {
    package static let app = "Desktop"

    /// Аргументы для `/usr/bin/open`. nil — хост пустой, начинается с «-» (сошёл бы за флаг) или с пробелами/управляющими символами.
    package static func openArguments(host: String, app: String = app, preset: MoonlightPreset) -> [String]? {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeHost(host), !app.isEmpty, !app.hasPrefix("-"), preset.isValid else { return nil }
        var args = ["-a", "Moonlight", "--args", "stream", host, app,
                    "--resolution", "\(preset.width)x\(preset.height)", "--fps", "\(preset.fps)"]
        if preset.bitrate != MoonlightPreset.autoBitrate { args += ["--bitrate", "\(preset.bitrate)"] }
        if let mode = preset.displayMode { args += ["--display-mode", mode.rawValue] }
        return args
    }

    /// Аргументы бинарника Moonlight для `quit "<хост>"`: завершить приложение на ПК (стрим закрывается). nil — хост негодный.
    package static func quitArguments(host: String) -> [String]? {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return isSafeHost(host) ? ["quit", host] : nil
    }

    /// Адрес или имя хоста: буквы, цифры, «.», «-», «:», «%», «_», скобки IPv6; не с «-».
    package static func isSafeHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253, !host.hasPrefix("-") else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-:%_[]"))
        return host.unicodeScalars.allSatisfy { allowed.contains($0) && $0.isASCII }
    }

    /// Строка для журнала, как её набрали бы в Терминале: `open -a Moonlight --args stream '100.1.2.3' 'Desktop' …`.
    package static func shellLine(_ arguments: [String]) -> String {
        (["open"] + arguments.map(quote)).joined(separator: " ")
    }

    /// Кавычки — только где нужно; одинарная кавычка внутри → `'\''`.
    package static func quote(_ s: String) -> String {
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:=@%"))
        if !s.isEmpty, s.unicodeScalars.allSatisfy({ plain.contains($0) && $0.isASCII }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
