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
    @State private var asksConsent = false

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
                ToggleRow(L("Прятать системный Dock"), subtitle: L("Останется только эта панель. При выключении всё вернётся, как было"),
                          systemImage: "eye.slash", isOn: Binding(
                              get: { dock.settings.hidesSystemDock },
                              set: { if $0 { asksConsent = true } else { dock.setHidesSystemDock(false) } }))
                Row(L("Виджеты"), subtitle: L("Мини-окно с кусочком другой программы, монитор нагрузки и музыка"), systemImage: "square.grid.2x2") {
                    Button(L("Настроить")) { DockWidgetsWindow.shared.show() }.buttonStyle(.graphite(.secondary, size: .compact))
                }
                HotKeyRecorderRow(action: .dockMiniWindow, title: L("Активное окно — в Dock или обратно"))
            }
            .disabled(!enabled)
            if let problem = dock.systemProblem {
                ListCard {
                    Row(L("Системный Dock не изменён"), subtitle: problem == .denied
                            ? L("Нет разрешения управлять System Events. Можно включить автоскрытие самому: ⌥⌘D")
                            : L("System Events не ответил. Можно переключить автоскрытие самому: ⌥⌘D"),
                        systemImage: "exclamationmark.triangle") {
                        if problem == .denied {
                            Button(L("Открыть настройки")) { Permissions.open(.automation) }.buttonStyle(.graphite(.secondary, size: .compact))
                        }
                    }
                }
            }
            if dock.canRestoreSystemDock {
                ListCard {
                    Row(L("Системный Dock спрятан"), subtitle: L("Mac Utils включил его автоскрытие"), systemImage: "dock.rectangle") {
                        Button(L("Вернуть системный Dock")) { dock.restoreSystemDock() }.buttonStyle(.graphite(.secondary, size: .compact))
                    }
                }
            }
            Footnote(L("Закрепить программу в панели — правый клик по её значку."))
        }
        .alert(L("Прятать системный Dock?"), isPresented: $asksConsent) {
            Button(L("Прятать")) { dock.setHidesSystemDock(true) }
            Button(L("Отмена"), role: .cancel) {}
        } message: {
            Text(dock.isSystemAutohideOn ? Self.consentAlreadyHidden : Self.consent)
        }
    }

    /// Что изменится (K1, K3). Обычные слова, без сокращений: это согласие.
    private static var consent: String {
        L("Mac Utils включит автоскрытие системного Dock — ту же настройку, что ⌥⌘D. Другие настройки Dock не меняются, он не перезапускается. macOS один раз спросит, можно ли управлять System Events.")
            + "\n\n" + edge + "\n\n"
            + L("Когда вы выключите это или выйдете из Mac Utils, прежнее значение вернётся. Если удалить Mac Utils, не выключив, Dock останется скрытым: нажмите ⌥⌘D.")
    }

    private static var consentAlreadyHidden: String {
        L("Автоскрытие системного Dock у вас уже включено: эта настройка не изменится, разрешение не понадобится.") + "\n\n" + edge
    }

    private static var edge: String {
        L("Чтобы Dock не выезжал поверх панели, курсор будет останавливаться чуть раньше края экрана с Dock. В полноэкранных программах и под стримом курсор свободен.")
    }
}
