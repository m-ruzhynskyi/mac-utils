import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUAppSwitcher
import MUScreenshot
import MUTextEditor

// MARK: - Переключатель

struct SwitcherPage: View {
    @AppStorage(Pref.switcher) private var enabled = true
    @AppStorage(Pref.switcherModifier) private var modifier = "option"
    @AppStorage(Pref.switcherPreviews) private var previews = true
    @ObservedObject private var permissions = PermissionsModel.shared
    @ObservedObject private var service = AppSwitcher.shared

    private var mod: String { modifier == "command" ? "⌘" : "⌥" }

    var body: some View {
        SettingsPage(.switcher, isOn: $enabled, toggleLabel: L("Переключатель приложений")) {
            ListCard {
                Row(L("Сочетание"), systemImage: "command") {
                    Segmented(selection: $modifier, options: [("option", "⌥ Tab"), ("command", L("⌘ Tab (заменить системный)"))])
                }
                .disabled(!enabled)
                ToggleRow(L("Показывать превью окон"), systemImage: "rectangle.on.rectangle", isOn: $previews)
                    .disabled(!enabled)
                if enabled && previews && !permissions.screenRecording {
                    PermissionRow(.screenRecording, state: .needed, purpose: L("Для превью нужно разрешение «Запись экрана»"),
                                  action: {
                                      Permissions.requestScreenRecording()
                                      Permissions.open(.screenRecording)
                                  },
                                  relaunchHint: true)
                }
                if enabled {
                    AccessibilityStatusRow(running: service.isRunning, readyText: L("Переключатель работает"))
                }
            }
            CollapsibleCard(L("Как пользоваться")) {
                HintRow(keys: [mod, "Tab"], text: L("Удерживайте %@ и нажимайте Tab, отпустите %@ — переход.", mod, mod))
                HintRow(keys: ["⇧", "Tab"], text: L("Назад по списку. Также работают ← и →."))
                HintRow(keys: ["Q"], text: L("Завершить выбранное приложение."))
                HintRow(keys: ["H"], text: L("Скрыть выбранное приложение."))
                HintRow(keys: ["Esc"], text: L("Закрыть без переключения."))
            }
            Footnote(L("Приложения идут в порядке последнего использования. Если у приложения нет окон, оно откроет новое, как при клике по Dock; свёрнутое окно разворачивается."))
        }
    }
}
