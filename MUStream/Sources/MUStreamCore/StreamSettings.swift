import Foundation

/// Що просимо в ПК.
public struct StreamSettings: Codable, Equatable, Sendable {
    public enum Codec: String, Codable, CaseIterable, Sendable { case auto, hevc, h264 }
    /// `space` — повний екран у власному просторі macOS (на екрані з вирізом — як `cover`); `cover` — вікно без рамки поверх усього екрана.
    public enum WindowMode: String, Codable, CaseIterable, Sendable { case window, space, cover }

    public var width = 1920
    public var height = 1080
    public var fps = 60
    /// Бітрейт, який людина вибрала сама; без вибору (`customBitrate == false`) — `autoBitrate`, як у Moonlight.
    public var bitrateKbps = 25_000
    public var customBitrate = false
    public var codec = Codec.auto
    /// Колір без прорідження: чіткіший кольоровий текст.
    public var yuv444 = false
    public var window = WindowMode.window
    public var sound = true
    public var macKeys = true
    public var app = ""
    /// «Не змінювати масштаб Mac» від Mac Utils; nil — лишити те, що збережено в MU Stream.
    public var keepScale: Bool?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StreamSettings()
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? d.width
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? d.height
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? d.fps
        bitrateKbps = try c.decodeIfPresent(Int.self, forKey: .bitrateKbps) ?? d.bitrateKbps
        // Збережене до «авто» (і пресети Mac Utils): не колишнє типове 25 Мбіт/с — значить, вибрали самі.
        customBitrate = try c.decodeIfPresent(Bool.self, forKey: .customBitrate) ?? (bitrateKbps != Self.legacyBitrate)
        codec = try c.decodeIfPresent(Codec.self, forKey: .codec) ?? d.codec
        yuv444 = try c.decodeIfPresent(Bool.self, forKey: .yuv444) ?? d.yuv444
        window = try c.decodeIfPresent(WindowMode.self, forKey: .window) ?? d.window
        sound = try c.decodeIfPresent(Bool.self, forKey: .sound) ?? d.sound
        macKeys = try c.decodeIfPresent(Bool.self, forKey: .macKeys) ?? d.macKeys
        app = try c.decodeIfPresent(String.self, forKey: .app) ?? d.app
        keepScale = try c.decodeIfPresent(Bool.self, forKey: .keepScale)
    }

    /// Колишнє типове значення: хто його мав, сам бітрейт не вибирав.
    static let legacyBitrate = 25_000
    public static let maxBitrate = 150_000

    /// Типовий бітрейт Moonlight (`StreamingPreferences::getDefaultBitrate`): множник роздільності — лінійно між
    /// 360p…4K, кадри — fps/30 (вище 60 — повільніше), 4:4:4 — удвічі; кбіт/с, ціле число Мбіт/с, не більше 150.
    public static func autoBitrate(width: Int, height: Int, fps: Int, yuv444: Bool) -> Int {
        let table: [(pixels: Double, factor: Double)] = [(640 * 360, 1), (854 * 480, 2), (1280 * 720, 5), (1920 * 1080, 10), (2560 * 1440, 20), (3840 * 2160, 40)]
        let pixels = Double(width * height)
        var factor = table.last!.factor
        if let upper = table.firstIndex(where: { pixels <= $0.pixels }) {
            if upper == 0 { factor = table[0].factor } else {
                let (a, b) = (table[upper - 1], table[upper])
                factor = (pixels - a.pixels) / (b.pixels - a.pixels) * (b.factor - a.factor) + a.factor
            }
        }
        if yuv444 { factor *= 2 }
        let rate = Double(fps), frames = (rate <= 60 ? rate : (rate / 60).squareRoot() * 60) / 30
        return min(Int((factor * frames).rounded()) * 1000, maxBitrate)
    }

    /// Що просити в ПК. `host444` — чи ПК вміє 4:4:4: не вміє — «авто» рахується без нього (як у Moonlight).
    public func bitrate(host444: Bool = true) -> Int {
        guard !customBitrate else { return bitrateKbps }
        // H.264 4:4:4 у ПК не просимо — і бітрейт для нього не подвоюємо.
        return Self.autoBitrate(width: width, height: height, fps: fps, yuv444: yuv444 && host444 && codec != .h264)
    }

    /// У межах, які витримує кодер; сторони парні.
    public var sanitized: StreamSettings {
        var s = self
        s.width = min(max(width, 640), 7680) & ~1
        s.height = min(max(height, 360), 4320) & ~1
        s.fps = min(max(fps, 10), 240)
        s.bitrateKbps = min(max(bitrateKbps, 500), Self.maxBitrate)
        return s
    }
}

/// Рідна роздільність панелі: її беремо, поки людина ще нічого не вибирала (як Moonlight).
public enum NativeMode {
    public struct Mode: Equatable, Sendable {
        public var width, height: Int
        public var flags: UInt32
        public init(width: Int, height: Int, flags: UInt32) { (self.width, self.height, self.flags) = (width, height, flags) }
    }

    /// `kDisplayModeNativeFlag` з IOGraphicsTypes.h.
    public static let nativeFlag: UInt32 = 0x0200_0000

    /// Режим із позначкою «рідний». Без неї — nil: найбільший режим буває буфером HiDPI, більшим за панель
    /// (віртуальні екрани, Sidecar, AirPlay), тож краще взяти поточні пікселі екрана. Сторони парні.
    public static func pick(_ modes: [Mode]) -> (width: Int, height: Int)? {
        guard let native = modes.first(where: { $0.flags & nativeFlag != 0 }) else { return nil }
        return (native.width & ~1, native.height & ~1)
    }
}

/// З чим програму на ПК запущено. Sunshine ставить режим дисплея ПК лише на `/launch`; `/resume` бере той, що вже є.
public struct LaunchedMode: Codable, Equatable, Sendable {
    public var appID, width, height, fps: Int
    public init(appID: Int, settings: StreamSettings) { (self.appID, width, height, fps) = (appID, settings.width, settings.height, settings.fps) }
    public var text: String { "\(width)×\(height)@\(fps)" }
}

/// Запустити програму на ПК, під’єднатися до запущеної, перезапустити її чи спершу спитати людину.
public enum LaunchPlan: Equatable, Sendable {
    case launch, resume, restart, ask

    /// `launched` — з чим ту саму програму запускали ми; nil — запустив хтось інший (Moonlight, інший Mac), і закрити її мовчки
    /// не можна: там може бути незбережене. Тоді — `ask`, як у Moonlight.
    /// Інша програма на ПК — `launch`, як і раніше: Sunshine сам вирішує, що з нею робити.
    public static func choose(currentGame: Int, wanted: LaunchedMode, launched: LaunchedMode?) -> LaunchPlan {
        guard currentGame != 0, currentGame == wanted.appID else { return .launch }
        guard let launched else { return .ask }
        return launched == wanted ? .resume : .restart
    }
}

/// Запит `/launch` або `/resume` — як у Moonlight-qt (`NvHTTP::startApp`) з типовими налаштуваннями.
public enum LaunchRequest {
    /// `key` — 16 байтів, `iv` — 16 байтів (перші 4 — rikeyid, старший байт перший).
    public static func query(appID: Int, settings: StreamSettings, surroundInfo: Int, key: Data, iv: Data, extra: String) -> String {
        let keyID = iv.prefix(4).reduce(Int32(0)) { $0 << 8 | Int32($1) }
        return [
            "appid=\(appID)", "mode=\(settings.width)x\(settings.height)x\(settings.fps)", "additionalStates=1",
            // «Optimize game settings» у Moonlight, типово ввімкнено. Без цього Sunshine (`dd_resolution_option=auto`) не ставить
            // дисплею ПК нашу роздільність, і картинка приходить у старому режимі дисплея з чорними смугами.
            "sops=1",
            "rikey=" + key.map { String(format: "%02x", $0) }.joined(), "rikeyid=\(keyID)", "localAudioPlayMode=0",
            "surroundAudioInfo=\(surroundInfo)", "remoteControllersBitmap=0", "gcmap=0", "gcpersist=0",
        ].joined(separator: "&") + extra
    }
}

/// Адреса, яку ввела людина або передав Mac Utils.
public struct HostAddress: Equatable, Sendable {
    public let host: String
    public let port: UInt16
    public static let defaultPort: UInt16 = 47989

    /// `ім’я`, `ім’я:порт`, `192.0.2.4`, `::1`, `[::1]:порт`. Усе інше — nil (щоб у запит не потрапило зайве).
    public init?(_ text: String) {
        var host = text.trimmingCharacters(in: .whitespacesAndNewlines), port: UInt16?
        if host.hasPrefix("["), let close = host.firstIndex(of: "]") {
            let tail = host[host.index(after: close)...]
            if !tail.isEmpty {
                guard tail.hasPrefix(":"), let p = UInt16(tail.dropFirst()) else { return nil }
                port = p
            }
            host = String(host[host.index(after: host.startIndex)..<close])
        } else if host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") {
            guard let p = UInt16(host[host.index(after: colon)...]) else { return nil }
            port = p
            host = String(host[..<colon])
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_:%")
        guard !host.isEmpty, host.count <= 253, !host.hasPrefix("-"), port != 0,
              host.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        self.host = host
        self.port = port ?? Self.defaultPort
    }

    /// Адреси VPN (Tailscale: 100.64.0.0/10, fd7a:115c:a1e0::/48, *.ts.net): менші пакети, бо тунель має менший MTU.
    public var isTailscale: Bool {
        let h = host.lowercased()
        if h.hasSuffix(".ts.net") || h.hasPrefix("fd7a:115c:a1e0:") { return true }
        let p = h.split(separator: ".").compactMap { UInt8($0) }
        return p.count == 4 && h.filter { $0 == "." }.count == 3 && p[0] == 100 && (64...127).contains(p[1])
    }
}
