import Foundation

/// Список ПК для меню и страницы «Windows-ПК»: что показывать (`pcs` — от приложения) и что делать (действия — тоже).
/// Свой у модуля только пресет экрана RDP каждого ПК.
@MainActor
package final class PCRemoteModel: ObservableObject {
    /// Первый — ПК, связанный до списка (id `main`); его подключает ⌃⌥⌘R.
    @Published package var pcs: [PCRemoteInfo] = []
    /// Выбранный на странице «Windows-ПК».
    @Published package var selectedID: String?
    @Published private var presets: [String: RDPPreset] = [:]

    /// Подключиться по RDP (пресет — выбранный у ПК, если не задан).
    package var connect: (_ id: String, _ preset: RDPPreset?) -> Void = { _, _ in }
    /// «+ ПК»: новый ПК в конец списка; вернуть его id (nil — список полон).
    package var addPC: () -> String? = { nil }
    package var removePC: (_ id: String) -> Void = { _ in }
    /// «Разбудить» (Wake-on-LAN) — только по нажатию.
    package var wake: (_ id: String) -> Void = { _ in }
    /// Перезагрузить, выключить, усыпить (§6.8) — только после подтверждения в строке ПК (сон — сразу).
    package var power: (_ id: String, _ action: PCPowerAction, _ force: Bool) -> Void = { _, _, _ in }
    /// «Заблокировать» из меню ⏻.
    package var lock: (_ id: String) -> Void = { _ in }
    /// «Оставить» у «не выключился», закрыть отказ.
    package var dismissPower: (_ id: String) -> Void = { _ in }
    package var openSettings: () -> Void = {}
    /// Клавиши ⌃⌥⌘R — как в «Горячих клавишах» (пусто — сочетание выключено).
    package var hotKeyKeys: () -> [String] = { [] }
    package var canAdd: () -> Bool = { true }

    private let defaults: UserDefaults
    private static let presetKey = "pcRemote.rdpPreset."

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    package var selected: PCRemoteInfo? {
        pcs.first { $0.id == selectedID } ?? pcs.first
    }

    /// Кого подключает ⌃⌥⌘R и строка палитры без имени: первый ПК с адресом.
    package var primary: PCRemoteInfo? { pcs.first { $0.host?.isEmpty == false } }

    package func preset(for id: String) -> RDPPreset {
        if let p = presets[id] { return p }
        return defaults.string(forKey: Self.presetKey + id).flatMap(RDPPreset.init(rawValue:)) ?? .fullRetina
    }

    package func setPreset(_ preset: RDPPreset, for id: String) {
        presets[id] = preset
        defaults.set(preset.rawValue, forKey: Self.presetKey + id)
    }

    /// ПК убран: его пресет больше не нужен.
    package func forgetPreset(of id: String) {
        presets[id] = nil
        defaults.removeObject(forKey: Self.presetKey + id)
    }
}
