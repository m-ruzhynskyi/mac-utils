import AppKit
import MUCore
import MUDesign
import MUHiddenScreen
import MUScreenShare
import MUWinter

/// Что «Зиме» нужно от приложения: идёт ли наша трансляция и какой экран — виртуальный дисплей «Скрытого экрана».
@MainActor
final class WinterAppEnvironment: WinterEnvironment {
    var isBroadcasting: Bool { ScreenShare.shared.isLive }
    func isExcludedDisplay(_ id: CGDirectDisplayID) -> Bool { CGDisplayVendorNumber(id) == HiddenDisplay.vendorID }
}

/// Связка «Зимы» с приложением: окружение, скрытие из трансляции, подменю «Зима ›» в меню значка.
@MainActor
final class WinterGlue: NSObject {
    static let shared = WinterGlue()
    private let environment = WinterAppEnvironment()
    private var connected = false

    private var winter: WinterController { WinterController.shared }

    /// Из `syncFeatures` при каждом изменении настроек: дёшево и без побочных эффектов, пока зима выключена.
    func sync() {
        if !connected {
            connected = true
            winter.environment = environment
            AppRouter.shared.shareHiddenWindowNumbers = {
                WinterController.shared.shareHiddenWindowNumbers.union(AdminOfferPanel.shared.windowNumbers)
            }
            winter.onChange.append { if ScreenShare.shared.isLive { ScreenShare.shared.refreshVideoFilter() } }
            // Окна «Зимы» появляются и без смены состояния (сброс сцены, новый монитор, панели мыши под декорациями).
            winter.onWindowsChange.append { if ScreenShare.shared.isLive { ScreenShare.shared.refreshVideoFilter() } }
        }
        winter.sync()
    }

    func shutdown() { winter.shutdown() }

    // MARK: Меню

    /// Пункт «Зима ›» для меню значка. Пока зима выключена, активны только «Включить зиму» и «Настройки зимы…».
    func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: L("Зима"), action: nil, keyEquivalent: "")
        item.submenu = submenu()
        return item
    }

    func submenu() -> NSMenu {
        let s = winter.settings
        let on = s.enabled
        let menu = NSMenu(title: L("Зима"))
        menu.autoenablesItems = false
        add(menu, L("Включить зиму"), state: on, #selector(toggleEnabled))
        add(menu, s.paused ? L("Возобновить") : L("Пауза"), enabled: on, #selector(togglePause))
        menu.addItem(.separator())

        let atmosphere = NSMenu()
        atmosphere.autoenablesItems = false
        let current = WinterAtmosphere.matching(s)
        for preset in WinterAtmosphere.allCases {
            add(atmosphere, preset.title, state: preset == current, enabled: on, #selector(applyPreset(_:)), object: preset.rawValue)
        }
        addSub(menu, L("Атмосфера"), atmosphere, enabled: on)

        let lights = NSMenu()
        lights.autoenablesItems = false
        add(lights, L("Гирлянда"), state: s.garlandOn, enabled: on, #selector(toggleGarland))
        lights.addItem(.separator())
        header(lights, L("Режим"))
        for m in GarlandMode.allCases { add(lights, m.title, state: s.garlandMode == m, enabled: on && s.garlandOn, #selector(setMode(_:)), object: m.rawValue) }
        header(lights, L("Цвета"))
        for p in GarlandPalette.allCases { add(lights, p.title, state: s.palette == p, enabled: on && s.garlandOn, #selector(setPalette(_:)), object: p.rawValue) }
        header(lights, L("Яркость"))
        for b in GarlandBrightness.allCases {
            add(lights, b.title, state: s.garlandBrightness == b, enabled: on && s.garlandOn, #selector(setBrightness(_:)), object: b.rawValue)
        }
        addSub(menu, L("Огни"), lights, enabled: on)
        menu.addItem(.separator())
        add(menu, L("Добавить ёлку"), enabled: winter.canAddTree, #selector(addTree)).toolTip = L("Не больше трёх; перетаскивается мышью")
        add(menu, L("Слепить снеговика"), enabled: winter.canAddSnowman, #selector(addSnowman)).toolTip =
            L("Или ⌥-клик по сугробу внизу экрана. Катайте ком — растёт; ком на ком — снеговик; двойной клик — разрушить")
        let glow = NSMenu()
        glow.autoenablesItems = false
        add(glow, L("Позвать случайного"), enabled: winter.canSummonGlow, #selector(summonGlow(_:)), object: "")
        glow.addItem(.separator())
        for k in GlowKind.allCases { add(glow, k.title, enabled: winter.canSummonGlow, #selector(summonGlow(_:)), object: k.rawValue) }
        glow.addItem(.separator())
        add(glow, L("Приходят сами"), state: s.glowAuto, enabled: on, #selector(toggleGlowAuto))
        addSub(menu, L("Сияющие звери"), glow, enabled: on)
        let guests = NSMenu()
        guests.autoenablesItems = false
        for k in GuestKind.allCases { add(guests, k.title, enabled: winter.canCallGuest(k), #selector(callGuest(_:)), object: k.rawValue) }
        guests.addItem(.separator())
        add(guests, L("Заходят сами"), state: s.guestsAuto, enabled: on, #selector(toggleGuestsAuto))
        addSub(menu, L("Позвать гостей"), guests, enabled: on)
        add(menu, L("Звуки зимы"), state: s.soundOn, enabled: on, #selector(toggleSound)).toolTip = L("Ветер, хруст снега, камин. Молчат на созвоне и на паузе")
        add(menu, L("Расчистить снег"), enabled: on, #selector(clearSnow))
        add(menu, L("Убрать декорации"), enabled: on && winter.hasDecorations, #selector(removeDecorations))
        menu.addItem(.separator())

        let perf = NSMenu()
        perf.autoenablesItems = false
        for p in WinterPerformance.allCases {
            let i = add(perf, p.title, state: s.performance == p, enabled: on, #selector(setPerformance(_:)), object: p.rawValue)
            i.toolTip = p.frameRateTitle
        }
        perf.addItem(.separator())
        add(perf, L("На батарее всегда Эко"), state: true, enabled: false, nil)
        addSub(menu, L("Производительность"), perf, enabled: on)
        add(menu, L("Обои…"), #selector(openWallpapers)).toolTip = L("Восемь своих зимних картин; ставятся только кнопкой в окне обоев")
        add(menu, L("Настройки зимы…"), #selector(openSettings))
        return menu
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, state: Bool = false, enabled: Bool = true, _ action: Selector?, object: Any? = nil) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = action == nil ? nil : self
        item.state = state ? .on : .off
        item.isEnabled = enabled
        item.representedObject = object
        return item
    }

    private func addSub(_ menu: NSMenu, _ title: String, _ sub: NSMenu, enabled: Bool) {
        let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        item.submenu = sub
        item.isEnabled = enabled
    }

    private func header(_ menu: NSMenu, _ title: String) {
        if #available(macOS 14, *) { menu.addItem(.sectionHeader(title: title)) }
    }

    @objc private func toggleEnabled() { winter.setEnabled(!winter.settings.enabled) }
    @objc private func togglePause() { winter.togglePause() }
    @objc private func clearSnow() { winter.clearSnow() }
    @objc private func addTree() { winter.addTree() }
    @objc private func addSnowman() { winter.addSnowman() }
    @objc private func removeDecorations() { winter.removeDecorations() }
    @objc private func toggleGuestsAuto() { winter.update { $0.guestsAuto.toggle() } }
    @objc private func toggleGlowAuto() { winter.update { $0.glowAuto.toggle() } }
    @objc private func toggleSound() { winter.update { $0.soundOn.toggle() } }
    @objc private func summonGlow(_ sender: NSMenuItem) {
        winter.summonGlow((sender.representedObject as? String).flatMap(GlowKind.init(rawValue:)))
    }
    @objc private func callGuest(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let k = GuestKind(rawValue: raw) else { return }
        winter.callGuest(k)
    }
    @objc private func toggleGarland() { winter.update { $0.garlandOn.toggle() } }
    @objc private func openSettings() { SettingsWindowController.shared.show(section: .winter) }
    @objc private func openWallpapers() {
        SettingsWindowController.shared.show(section: .winter)
        WinterWallpaperManager.shared.showPicker = true
    }

    @objc private func applyPreset(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let p = WinterAtmosphere(rawValue: raw) else { return }
        winter.apply(p)
    }
    @objc private func setMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let m = GarlandMode(rawValue: raw) else { return }
        winter.update { $0.garlandMode = m }
    }
    @objc private func setPalette(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let p = GarlandPalette(rawValue: raw) else { return }
        winter.update { $0.palette = p }
    }
    @objc private func setBrightness(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let b = GarlandBrightness(rawValue: raw) else { return }
        winter.update { $0.garlandBrightness = b }
    }
    @objc private func setPerformance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let p = WinterPerformance(rawValue: raw) else { return }
        winter.update { $0.performance = p }
    }
}
