import SwiftUI
import MUCore
import MUDesign
import MULink
import MUPCDesktop
import MUPCClipboard
import MUPCFiles
import MUPCLinks
import MUPCRemote
import MUPCStatus

// MARK: - Windows-ПК

/// Макет: доска «Настройки» (`Main.dc.html`), раздел «Windows-ПК». Здесь — MU Link: связь с Mac Utils Share на ПК,
/// и клавиатура Mac в Moonlight (MOON-2, подстраница). Остальные блоки (буфер, файлы, ссылки) добавятся своими задачами.
struct PCPage: View {
    @State private var moonlightHost: String?
    /// Подстраница «Клавиатура Mac в Moonlight» (MOON-2) открыта.
    @State private var showKeys: Bool
    /// Подстраница «ДБЖ на ПК» (MOON-7) открыта.
    @State private var showPower: Bool
    private let keyPersistent = ShareIdentitySigner.isPersistent

    init(showKeys: Bool = false, showPower: Bool = false) {
        _showKeys = State(initialValue: showKeys)
        _showPower = State(initialValue: showPower)
    }

    var body: some View {
        if showKeys {
            MoonlightKeysPage(back: { showKeys = false })
        } else if showPower {
            PCPowerPage(back: { showPower = false })
        } else {
            SettingsPage(.pc, subtitle: SettingsSection.pc.subtitle) {
                if !keyPersistent {
                    Banner(.warning, title: L("Ключ этого Mac не сохраняется."), message: L("Связать с ПК можно будет после перезапуска Mac Utils.")) { EmptyView() }
                }
                // Этап ③: несколько ПК — карточки, экран RDP; ниже — связь MU Link выбранного (у первого — адрес из Moonlight).
                PCRemoteSettingsView(model: PCRemoteCenter.model, fallbackID: LinkRoster.mainID) { id in
                    LinkSettingsView(client: PCRemoteCenter.client(for: id), defaultHost: id == LinkRoster.mainID ? moonlightHost : nil)
                        .id(id)
                }
                PCWakeToggle()
                PCStatusSettingsView(monitor: PCStatusCenter.monitor, actions: PCStatusCenter.actions)
                PCDesktopSettingsRow(session: PCDesktopCenter.session, hotKey: PCDesktopCenter.hotKeyTitle)
                // winapp-hidden-1212: обе настройки Windows App — в своей группе.
                WindowsAppSettingsGroup()
                GroupLabel(L("Между Mac и ПК"))
                PCClipboardCard(service: PCClipboardService.shared)
                MoonlightKeysRow(open: { showKeys = true })
                // Файлы — в «Между Mac и ПК», сразу под клавиатурой (доска «Настройки»).
                PCFilesSettingsView()
                PCLinksCard(service: PCLinkService.shared)
                PCPowerRow(open: { showPower = true })
            }
            .onAppear { if moonlightHost == nil { moonlightHost = MoonlightHosts.defaultAddress() } }
        }
    }
}

/// «Показывать «Разбудить»»: кнопка Wake-on-LAN в строке ПК панели значка, когда ПК не в сети. По умолчанию выключено
/// (решение 21.12): будить ПК нужно редко, а строка с подсказкой про сеть занимала место у каждого ПК.
struct PCWakeToggle: View {
    @AppStorage(Pref.pcShowWake) private var enabled = false

    var body: some View {
        ListCard {
            ToggleRow(L("Показывать «Разбудить»"),
                      subtitle: L("Кнопка в строке ПК, когда ПК не в сети: будит его по сети (Wake-on-LAN), если Mac в той же сети"),
                      systemImage: "sunrise", isOn: $enabled)
        }
    }
}
