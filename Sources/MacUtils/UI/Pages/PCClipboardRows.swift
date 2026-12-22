import SwiftUI
import MUCore
import MUDesign
import MUPCClipboard

// MARK: - Windows-ПК → Общий буфер обмена (MOON-1)

/// Блок «Общий буфер обмена» (макет `Main.dc.html`, «Между Mac и ПК»): выключатель, «Когда», «Не передавать пароли»
/// и «Буфер с ПК» — последние 3 записи.
struct PCClipboardCard: View {
    @ObservedObject var service: PCClipboardService
    @AppStorage(Pref.pcClipboard) private var enabled = true
    @AppStorage(Pref.pcClipboardAlways) private var always = false
    @AppStorage(Pref.pcClipboardKeepPasswords) private var keepPasswords = true
    var now = Date()

    var body: some View {
        ListCard {
            ToggleRow(L("Общий буфер обмена"),
                      subtitle: L("Скопировали на Mac — вставили на ПК, и наоборот. Текст, ссылки, картинки. Скрин Win+Shift+S сразу в буфере Mac"),
                      systemImage: "doc.on.clipboard", isOn: $enabled)
            if enabled {
                Row(L("Когда"), subtitle: PCClipboardCopy.whenSubtitle(always: always, active: service.active)) {
                    Segmented(selection: $always, options: [(false, L("Пока открыт стрим")), (true, L("Всегда"))])
                }
                ToggleRow(L("Не передавать пароли"), subtitle: L("Что менеджеры паролей пометили скрытым, остаётся на своём компьютере"),
                          systemImage: "lock", isOn: $keepPasswords)
                ForEach(service.recent) { entry in
                    Row(entry.preview, subtitle: PCClipboardCopy.entrySubtitle(entry, now: now), systemImage: PCClipboardCopy.symbol(entry.kind)) {
                        EmptyView()
                    }
                }
            }
        }
        .onChange(of: enabled) { _ in service.settingsChanged() }
        .onChange(of: always) { _ in service.settingsChanged() }
        .onChange(of: keepPasswords) { _ in service.settingsChanged() }
    }
}

enum PCClipboardCopy {
    static func whenSubtitle(always: Bool, active: Bool) -> String {
        let base = always ? L("Всегда, пока ПК на связи") : L("Только пока ПК открыт в MU Stream или Moonlight: к ПК есть доступ и у других людей")
        return active ? L("%@ · сейчас работает", base) : base
    }

    static func entrySubtitle(_ e: PCClipEntry, now: Date) -> String {
        let kind: String
        switch e.kind {
        case .text: kind = L("Текст с ПК")
        case .link: kind = L("Ссылка с ПК")
        case .image: kind = L("Картинка с ПК")
        }
        return L("%@ · %@ · уже в буфере Mac", kind, PCClipEntry.ago(e.at, now: now))
    }

    static func symbol(_ kind: PCClipEntry.Kind) -> String {
        switch kind {
        case .text: return "textformat"
        case .link: return "link"
        case .image: return "photo"
        }
    }
}
