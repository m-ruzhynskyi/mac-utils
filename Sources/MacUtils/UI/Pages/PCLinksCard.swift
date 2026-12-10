import SwiftUI
import MUCore
import MUDesign
import MUPCLinks

// MARK: - Windows-ПК → Ссылки на ПК (MOON-5)

/// Блок «Ссылки на ПК» (макет `Main.dc.html`, «Между Mac и ПК»): выключатель, ⌥⌘O, поле «Открыть ссылку на ПК».
struct PCLinksCard: View {
    @ObservedObject var service: PCLinkService
    @AppStorage(Pref.pcLinks) private var enabled = true

    var body: some View {
        ListCard {
            Row(L("Ссылки на ПК"), subtitle: PCLinksCopy.subtitle(linked: service.linked), systemImage: "link") {
                Keycap(HotKeyRegistry.combo(for: .openOnPC), compact: true)
                Toggle(L("Ссылки на ПК"), isOn: $enabled).toggleStyle(.graphite)
            }
            if enabled, service.linked {
                Row(L("Открыть ссылку на ПК"), subtitle: PCLinksCopy.fieldSubtitle(online: service.online, waiting: service.waiting)) {
                    PCLinkField(service: service).frame(width: 360)
                }
            }
        }
        .onChange(of: enabled) { _ in PCLinksGlue.syncHotKey() }
    }
}

enum PCLinksCopy {
    static var selectOnMac: String { L("Выделите ссылку в программе на Mac — из окна Moonlight её не взять") }

    static func subtitle(linked: Bool) -> String {
        linked ? L("«Открыть на ПК» в меню «Службы» и по сочетанию на выделенной ссылке. Только http и https")
               : L("Работает после связи с %@ на ПК — выше. Только http и https", PCAppName.current)
    }

    static func fieldSubtitle(online: Bool, waiting: Int) -> String {
        var s = online ? L("Откроется в браузере ПК по умолчанию") : L("ПК не на связи — можно оставить «Открыть, когда вернётся»")
        if waiting > 0 { s += " · " + L("ждут ПК: %lld", waiting) }
        return s
    }
}
