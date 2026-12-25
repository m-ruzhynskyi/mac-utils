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
    @State private var displays: [DockDisplayChoice] = []

    var body: some View {
        SettingsPage(.dock, isOn: $enabled, toggleLabel: "Dock") {
            if enabled {
                ListCard { AccessibilityStatusRow(running: dock.isRunning, readyText: L("Dock работает")) }
            }
            GroupLabel(L("Где показывать"))
            ListCard {
                ForEach(displays) { display in
                    Row(display.name, subtitle: Self.details(display), systemImage: "display") {
                        ToolsSegmented(selection: placement(display.id), options: Self.placements).frame(width: 300)
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel(L("Место Dock: %@", display.name))
                    }
                }
            }
            .disabled(!enabled)
            .onAppear { displays = dock.displayChoices }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in displays = dock.displayChoices }
            if !displays.isEmpty, displays.allSatisfy({ dock.settings.placement($0.id) == .none }) {
                Footnote(L("Сейчас панели нет ни на одном мониторе."))
            }
            GroupLabel(L("Настройка"))
            ListCard {
                ToggleRow(L("Скрывать автоматически"), subtitle: L("Панель выезжает, когда курсор у её края экрана"),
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
                ToggleRow(L("Фоновые программы"), subtitle: L("Плитка в конце панели: что запущено, но окон не имеет"),
                          systemImage: "moon.zzz", isOn: $dock.settings.showsBackground)
                if dock.settings.showsBackground {
                    Row(L("Предлагать закрыть"), subtitle: L("Если столько дней программу не открывали. Сами ничего не закрываем"), systemImage: "clock") {
                        ToolsSegmented(selection: $dock.settings.backgroundDays, options: Self.backgroundDays).frame(width: 300)
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel(L("Предлагать закрыть"))
                    }
                }
                ToggleRow(L("Показывать Dock в трансляции"), subtitle: L("Зрители увидят значки. Окна, превью, меню и программы «Скрытого экрана» — нет"),
                          systemImage: "dot.radiowaves.left.and.right", isOn: $dock.settings.showsOnStream)
                ToggleRow(L("Прятать системный Dock"), subtitle: L("Останется только эта панель. При выключении всё вернётся, как было"),
                          systemImage: "eye.slash", isOn: Binding(
                              get: { dock.settings.hidesSystemDock },
                              set: { if $0 { asksConsent = true } else { dock.setHidesSystemDock(false) } }))
                Row(L("Виджеты"), subtitle: L("Мини-окно с кусочком другой программы, монитор нагрузки и музыка"), systemImage: "square.grid.2x2") {
                    Button(L("Настроить")) { DockWidgetsWindow.shared.show() }.buttonStyle(.graphite(.secondary, size: .compact))
                }
                HotKeyRecorderRow(action: .dockMiniWindow, title: L("Активное окно — в Dock или обратно"))
                HotKeyRecorderRow(action: .dockWatchArea, title: L("Выбрать область для слежения"))
                HotKeyRecorderRow(action: .dockRemoveArea, title: L("Убрать область слежения"))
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
            if dock.settings.showsBackground, !dock.settings.backgroundKept.isEmpty {
                GroupLabel(L("Не предлагать закрыть"))
                ListCard {
                    ForEach(dock.settings.backgroundKept, id: \.self) { id in
                        appRow(id, button: L("Предлагать"), label: L("Предлагать закрыть: %@", dock.appInfo(id).name)) { dock.settings.setKept(false, id) }
                    }
                }
                .disabled(!enabled)
            }
            if !dock.settings.hiddenApps.isEmpty {
                GroupLabel(L("Не показываются в Dock"))
                ListCard {
                    ForEach(dock.settings.hiddenApps, id: \.self) { id in
                        appRow(id, button: L("Показывать"), label: L("Показывать в Dock: %@", dock.appInfo(id).name)) { dock.settings.setHidden(false, id) }
                    }
                }
                .disabled(!enabled)
                Footnote(L("Сами программы работают дальше. В системном Dock и при переключении программ они остаются."))
            }
            Footnote(L("Закрепить программу или убрать её значок — правый клик по значку в панели."))
        }
        .alert(L("Прятать системный Dock?"), isPresented: $asksConsent) {
            Button(L("Прятать")) { dock.setHidesSystemDock(true) }
            Button(L("Отмена"), role: .cancel) {}
        } message: {
            Text(dock.isSystemAutohideOn ? Self.consentAlreadyHidden : Self.consent)
        }
    }

    private func appRow(_ id: String, button: String, label: String, action: @escaping () -> Void) -> some View {
        let app = dock.appInfo(id)
        return RowContainer(app.name) {
            Image(nsImage: app.icon).resizable().frame(width: 28, height: 28).accessibilityHidden(true)
        } trailing: {
            Button(button, action: action).buttonStyle(.graphite(.secondary, size: .compact)).accessibilityLabel(label)
        }
    }

    private static var backgroundDays: [(value: Int, title: String)] {
        DockSettings.backgroundDaysChoices.map { ($0, $0 == 0 ? L("Никогда") : L("%lld дней", $0)) }
    }

    private static var placements: [(value: DockPlacement, title: String)] {
        [(.left, L("Слева")), (.bottom, L("Снизу")), (.right, L("Справа")), (.none, L("Нет"))]
    }

    private static func details(_ display: DockDisplayChoice) -> String {
        let size = "\(Int(display.size.width)) × \(Int(display.size.height))"
        return display.isMain ? L("Основной") + " · " + size : size
    }

    private func placement(_ display: String) -> Binding<DockPlacement> {
        Binding(get: { dock.settings.placement(display) }, set: { dock.settings.placements[display] = $0 })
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
