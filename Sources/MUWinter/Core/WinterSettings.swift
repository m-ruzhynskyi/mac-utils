import Foundation

package enum WinterWind: String, Codable, CaseIterable, Sendable {
    case gusts, left, right
    package var title: String {
        switch self {
        case .gusts: return L("Порывами")
        case .left: return L("Влево")
        case .right: return L("Вправо")
        }
    }
}

package enum GarlandMode: String, Codable, CaseIterable, Sendable {
    case breath, steady, chase, twinkle
    package var title: String {
        switch self {
        case .breath: return L("Дыхание")
        case .steady: return L("Статично")
        case .chase: return L("Бегущий огонь")
        case .twinkle: return L("Мерцание")
        }
    }
    /// При «Уменьшить движение» остаются только статика и медленное дыхание (ТЗ 1.3).
    package func calm() -> GarlandMode { self == .breath ? .breath : .steady }
}

package enum GarlandPalette: String, Codable, CaseIterable, Sendable {
    case warm, multi, cold
    package var title: String {
        switch self {
        case .warm: return L("Тёплые")
        case .multi: return L("Разноцветные")
        case .cold: return L("Холодные")
        }
    }
    /// Цвета лампочек по кругу, 0xRRGGBB.
    package var colors: [UInt32] {
        switch self {
        case .warm: return [0xFFC14D, 0xFF8A4D, 0xFFE08A]
        case .multi: return [0xFFC14D, 0xFF5E5E, 0x6EC1FF, 0xFFE08A, 0x9BE07A]
        case .cold: return [0x9CD8FF, 0xE8F6FF, 0x7FB2FF]
        }
    }
}

package enum GarlandBrightness: String, Codable, CaseIterable, Sendable {
    case dim, normal, bright
    package var title: String {
        switch self {
        case .dim: return L("Приглушённо")
        case .normal: return L("Обычно")
        case .bright: return L("Ярко")
        }
    }
    package var value: Double {
        switch self {
        case .dim: return WinterConstants.brightness[0]
        case .normal: return WinterConstants.brightness[1]
        case .bright: return WinterConstants.brightness[2]
        }
    }
}

package enum WinterPerformance: String, Codable, CaseIterable, Sendable {
    case eco, balance, max
    package var title: String {
        switch self {
        case .eco: return L("Эко")
        case .balance: return L("Баланс")
        case .max: return L("Максимум")
        }
    }
    package var frameRate: Int {
        switch self {
        case .eco: return WinterConstants.frameRates[0]
        case .balance: return WinterConstants.frameRates[1]
        case .max: return WinterConstants.frameRates[2]
        }
    }
    package var frameRateTitle: String { self == .max ? L("до %lld к/с", frameRate) : L("%lld к/с", frameRate) }
    /// Доля снежинок от плотности: Эко экономит и на частицах.
    package var flakeShare: Double { self == .eco ? 0.6 : 1 }
}

/// Пресеты «Атмосферы» (ТЗ 1.3, 1.7). Звук они не включают — в этом этапе его нет вовсе.
package enum WinterAtmosphere: String, Codable, CaseIterable, Sendable {
    case quietEvening, blizzard, morningAfter, garlandOnly
    package var title: String {
        switch self {
        case .quietEvening: return L("Тихий вечер")
        case .blizzard: return L("Метель")
        case .morningAfter: return L("Утро после снегопада")
        case .garlandOnly: return L("Только гирлянда")
        }
    }

    package func apply(to s: inout WinterSettings) {
        switch self {
        case .quietEvening:
            s.snowOn = true; s.density = 2; s.speed = 2; s.wind = .gusts; s.windStrength = 2
            s.garlandOn = true; s.garlandMode = .breath; s.palette = .warm
            s.soundWind = 1; s.soundCrunch = 2; s.soundFire = 3
        case .blizzard:
            s.snowOn = true; s.density = 5; s.speed = 4; s.wind = .gusts; s.windStrength = 5
            s.garlandOn = true; s.garlandMode = .twinkle; s.palette = .cold
            s.soundWind = 5; s.soundCrunch = 1; s.soundFire = 1
        case .morningAfter:
            s.snowOn = true; s.density = 1; s.speed = 2; s.wind = .gusts; s.windStrength = 1
            s.garlandOn = true; s.garlandMode = .steady; s.palette = .warm
            s.soundWind = 1; s.soundCrunch = 3; s.soundFire = 0
        case .garlandOnly:
            s.snowOn = false
            s.garlandOn = true
            s.soundWind = 0; s.soundCrunch = 0; s.soundFire = 3
        }
    }

    /// Какой пресет совпадает с настройками (галочка в меню), nil — свои настройки.
    package static func matching(_ s: WinterSettings) -> WinterAtmosphere? {
        allCases.first { preset in
            var copy = s
            preset.apply(to: &copy)
            return copy == s
        }
    }
}

/// Гости (этап 4): кто приходит.
package enum GuestKind: String, Codable, CaseIterable, Sendable {
    case penguin, bullfinches, hare, fox
    package var title: String {
        switch self {
        case .penguin: return L("Пингвинёнок")
        case .bullfinches: return L("Снегири")
        case .hare: return L("Заяц")
        case .fox: return L("Лиса")
        }
    }
}

/// Все настройки «Зимы». Хранятся одним JSON в UserDefaults (`WinterSettingsStore`).
package struct WinterSettings: Codable, Equatable, Sendable {
    package var enabled = false
    package var paused = false

    // Снег
    package var snowOn = true
    package var density = 3
    package var flakeSize = 3
    package var speed = 3
    package var wind: WinterWind = .gusts
    package var windStrength = 3
    package var depth = true
    package var driftsOnWindows = true
    package var driftOnDock = true
    package var driftsOnGround = true

    // Огни
    package var garlandOn = true
    package var garlandMode: GarlandMode = .breath
    package var palette: GarlandPalette = .warm
    package var garlandBrightness: GarlandBrightness = .normal
    package var starsAndTrees = true

    // Мониторы: выключенные экраны (UUID дисплея), над полноэкранными программами.
    package var disabledDisplays: [String] = []
    package var overFullscreen = false

    // Общее
    package var showInCapture = false
    package var noDriftApps: [String] = []
    package var pauseApps: [String] = [WinterSettings.moonlightBundleID]
    package var performance: WinterPerformance = .balance
    package var pauseDuringBroadcast = true

    // Гости
    package var guestKinds: [GuestKind] = [.penguin, .bullfinches, .hare]
    package var guestsAuto = true
    /// Раз в сколько минут заходят сами: 10, 20 или 60.
    package var guestInterval = 20

    package static let guestIntervals = [20, 10, 60]

    // Сияющие звери
    package var glowKinds: [GlowKind] = GlowKind.allCases
    /// false — только по вызову.
    package var glowAuto = true
    /// Раз в сколько минут приходят сами: 10, 30 или 60.
    package var glowInterval = 30
    /// Яркость 1…5 (5 — как в макете).
    package var glowBrightness = 5
    /// Отсвет на снег и окна рядом.
    package var glowLight = true

    // Звук (этап 6): по умолчанию выключен; громкости 0…5.
    package var soundOn = false
    package var soundWind = 2
    package var soundCrunch = 2
    package var soundFire = 3

    package static let glowIntervals = [30, 10, 60]
    /// Яркость зверя 0.4…1 по ползунку 1…5.
    package var glowAlpha: Double { 0.4 + 0.15 * Double(min(5, max(1, glowBrightness)) - 1) }
    package static let moonlightBundleID = "com.moonlight-stream.Moonlight"

    package init() {}

    /// Значения в допустимых пределах (после ручной правки файла или старой версии).
    package func normalized() -> WinterSettings {
        var s = self
        s.density = min(5, max(1, s.density))
        s.flakeSize = min(5, max(1, s.flakeSize))
        s.speed = min(5, max(1, s.speed))
        s.windStrength = min(5, max(1, s.windStrength))
        if !Self.guestIntervals.contains(s.guestInterval) { s.guestInterval = 20 }
        var seen = Set<GuestKind>()
        s.guestKinds = s.guestKinds.filter { seen.insert($0).inserted }
        if !Self.glowIntervals.contains(s.glowInterval) { s.glowInterval = 30 }
        s.glowBrightness = min(5, max(1, s.glowBrightness))
        var seenGlow = Set<GlowKind>()
        s.glowKinds = s.glowKinds.filter { seenGlow.insert($0).inserted }
        s.soundWind = min(5, max(0, s.soundWind))
        s.soundCrunch = min(5, max(0, s.soundCrunch))
        s.soundFire = min(5, max(0, s.soundFire))
        return s
    }

    // Чтение с недостающими ключами: новые поля получают значения по умолчанию.
    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WinterSettings()
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? def }
        enabled = v(.enabled, d.enabled); paused = v(.paused, d.paused)
        snowOn = v(.snowOn, d.snowOn); density = v(.density, d.density); flakeSize = v(.flakeSize, d.flakeSize)
        speed = v(.speed, d.speed); wind = v(.wind, d.wind); windStrength = v(.windStrength, d.windStrength)
        depth = v(.depth, d.depth); driftsOnWindows = v(.driftsOnWindows, d.driftsOnWindows)
        driftOnDock = v(.driftOnDock, d.driftOnDock); driftsOnGround = v(.driftsOnGround, d.driftsOnGround)
        garlandOn = v(.garlandOn, d.garlandOn); garlandMode = v(.garlandMode, d.garlandMode); palette = v(.palette, d.palette)
        garlandBrightness = v(.garlandBrightness, d.garlandBrightness); starsAndTrees = v(.starsAndTrees, d.starsAndTrees)
        disabledDisplays = v(.disabledDisplays, d.disabledDisplays); overFullscreen = v(.overFullscreen, d.overFullscreen)
        showInCapture = v(.showInCapture, d.showInCapture); noDriftApps = v(.noDriftApps, d.noDriftApps)
        pauseApps = v(.pauseApps, d.pauseApps); performance = v(.performance, d.performance)
        pauseDuringBroadcast = v(.pauseDuringBroadcast, d.pauseDuringBroadcast)
        guestKinds = (try? c.decodeIfPresent([String].self, forKey: .guestKinds))?.compactMap(GuestKind.init(rawValue:)) ?? d.guestKinds
        guestsAuto = v(.guestsAuto, d.guestsAuto); guestInterval = v(.guestInterval, d.guestInterval)
        glowKinds = (try? c.decodeIfPresent([String].self, forKey: .glowKinds))?.compactMap(GlowKind.init(rawValue:)) ?? d.glowKinds
        glowAuto = v(.glowAuto, d.glowAuto); glowInterval = v(.glowInterval, d.glowInterval)
        glowBrightness = v(.glowBrightness, d.glowBrightness); glowLight = v(.glowLight, d.glowLight)
        soundOn = v(.soundOn, d.soundOn); soundWind = v(.soundWind, d.soundWind)
        soundCrunch = v(.soundCrunch, d.soundCrunch); soundFire = v(.soundFire, d.soundFire)
        self = normalized()
    }
}

/// Хранение настроек: UserDefaults, ключ `winter.settings`. В тестах — свой экземпляр UserDefaults.
package final class WinterSettingsStore {
    package static let key = "winter.settings"
    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    package func load() -> WinterSettings {
        guard let data = defaults.data(forKey: Self.key),
              let s = try? JSONDecoder().decode(WinterSettings.self, from: data) else { return WinterSettings() }
        return s
    }

    package func save(_ s: WinterSettings) {
        if let data = try? JSONEncoder().encode(s.normalized()) { defaults.set(data, forKey: Self.key) }
    }
}
