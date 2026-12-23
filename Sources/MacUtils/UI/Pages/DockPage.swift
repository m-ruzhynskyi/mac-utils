import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUDock

// MARK: - Dock

struct DockPage: View {
    @AppStorage(Pref.dock) private var enabled = false
    @ObservedObject private var dock = DockController.shared
    @ObservedObject private var permissions = PermissionsModel.shared

    var body: some View {
        SettingsPage(.dock, isOn: $enabled, toggleLabel: "Dock") {
            if enabled {
                ListCard { AccessibilityStatusRow(running: dock.isRunning, readyText: L("Dock работает")) }
            }
            GroupLabel(L("Настройка"))
            ListCard {
                ToggleRow(L("Скрывать автоматически"), subtitle: L("Панель выезжает, когда курсор у нижнего края экрана"),
                          systemImage: "dock.arrow.down.rectangle", isOn: $dock.settings.autoHide)
                ToggleRow(L("Превью окон при наведении"), subtitle: L("Наведите курсор на программу и выберите нужное окно"),
                          systemImage: "rectangle.on.rectangle", isOn: $dock.settings.hoverPreview)
                if enabled && dock.settings.hoverPreview && !permissions.screenRecording {
                    PermissionRow(.screenRecording, state: .needed, purpose: L("Без разрешения «Запись экрана» вместо картинок окон будет список"),
                                  action: {
                                      Permissions.requestScreenRecording()
                                      Permissions.open(.screenRecording)
                                  },
                                  relaunchHint: true)
                }
                ToggleRow(L("Корзина"), subtitle: L("Системная: открывается в Finder, файлы можно перетащить на неё"),
                          systemImage: "trash", isOn: $dock.settings.showsTrash)
            }
            .disabled(!enabled)
            Footnote(L("Системный Dock остаётся как был. Чтобы он не занимал место рядом с этой панелью, включите его автоскрытие: ⌥⌘D."))
            Footnote(L("Закрепить программу в панели — правый клик по её значку."))
        }
    }
}
