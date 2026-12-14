import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUFeatureCatalog
import MUL10n
import MUTheme
import MUUpdate
import MUScreenshot
import MUTextEditor

// MARK: - Общие

struct GeneralPage: View {
    @ObservedObject private var permissions = PermissionsModel.shared
    @ObservedObject private var hotKeys = HotKeyPrefs.shared
    @ObservedObject private var updater = Updater.shared
    /// Разрешения — только те, что нужны включённым функциям (каталог «Функции»).
    @ObservedObject private var features = FeatureGlue.model
    @ObservedObject private var language = LanguageModel.shared
    @AppStorage(Pref.menuBarIcon) private var menuBarIcon = true
    @AppStorage(Pref.showInDock) private var showInDock = false
    @AppStorage(Pref.autoUpdate) private var autoUpdate = true
    @AppStorage(Pref.themeMode) private var themeRaw = ThemeMode.default.rawValue
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        SettingsPage(.general) {
            if MoveToApplications.showsBanner {
                Banner(.warning, title: L("Mac Utils не в «Программах»"), message: L("Оттуда запущенное приложение не может само обновляться.")) {
                    Button(L("Перенести…")) { MoveToApplications.presentOffer() }.buttonStyle(.graphite(.primary, size: .compact))
                }
            }
            // Пока выбор языка скрыт до выпуска — строки нет.
            LanguageSettingsSection(model: language)
            ListCard {
                ToggleRow(L("Открывать при входе в систему"), subtitle: L("Mac Utils запускается вместе с macOS"), systemImage: "power",
                          isOn: Binding(get: { permissions.launchAtLogin }, set: { permissions.setLaunchAtLogin($0) }))
                ToggleRow(L("Обновляться автоматически"), subtitle: L("Скачивать и ставить новые версии"),
                          systemImage: "arrow.triangle.2.circlepath", isOn: $autoUpdate)
                ToggleRow(L("Значок в строке меню"),
                          subtitle: L("Клик — панель «Инструменты» со вкладками прямо под значком (или %@). Настройки и выход — в шапке панели.", HotKeyRegistry.combo(for: .tools).title),
                          systemImage: "menubar.rectangle", isOn: $menuBarIcon)
                ToggleRow(L("Показывать в Dock"),
                          subtitle: showInDock ? L("Mac Utils показан в Dock: клик по значку открывает настройки.") : L("Mac Utils работает в фоне, без иконки в Dock."),
                          systemImage: "dock.rectangle", isOn: $showInDock)
                Row(L("Тема"), subtitle: themeSubtitle, systemImage: "circle.lefthalf.filled") {
                    Segmented(selection: themeBinding, options: [
                        (.system, L("Как в системе (тема)")), (.light, L("Светлая")), (.dark, L("Тёмная")),
                    ])
                }
            }
            Footnote(L("Открыть это окно: запустите приложение ещё раз или нажмите %@. Все сочетания — в разделе «Горячие клавиши».", HotKeyRegistry.combo(for: .settings).title))
            Footnote(L("Тема применяется сразу ко всем окнам Mac Utils: настройкам, панели в строке меню, редактору и плееру. Настройки macOS не меняются."))
            if menuBarIcon {
                Footnote(L("Какие вкладки показывать в панели — в разделе «Панель в строке меню»."))
            }

            GroupLabel(L("Разрешения"))
            if needed.isEmpty {
                Footnote(L("Включённым функциям разрешения не нужны. Включите функцию, которой они нужны, — macOS спросит тогда."))
            } else {
                ListCard {
                    if needs(.accessibility) {
                        PermissionRow(.accessibility, state: permissions.accessibility ? .granted : .needed,
                                      purpose: L("Нужен: %@", who(.accessibility)),
                                      action: {
                                          Permissions.requestAccessibility()
                                          Permissions.open(.accessibility)
                                      },
                                      statusText: permissions.accessibility ? L("Универсальный доступ выдан")
                                          : L("Универсальный доступ: нужен — %@", who(.accessibility)))
                    }
                    if needs(.screenRecording) {
                        PermissionRow(.screenRecording, state: permissions.screenRecording ? .granted : .needed,
                                      purpose: L("Нужна: %@", who(.screenRecording)),
                                      action: {
                                          Permissions.requestScreenRecording()
                                          Permissions.open(.screenRecording)
                                      },
                                      relaunchHint: true,
                                      statusText: permissions.screenRecording ? L("Запись экрана разрешена")
                                          : L("Запись экрана: нужна — %@", who(.screenRecording)))
                    }
                    if needs(.microphone) {
                        PermissionRow(.microphone, state: microphoneState,
                                      purpose: L("Нужен: %@", who(.microphone)),
                                      actionTitle: permissions.microphone == .notAsked ? L("Разрешить") : L("Открыть настройки"),
                                      action: {
                                          if permissions.microphone == .notAsked { Permissions.requestMicrophone() }
                                          else { Permissions.open(.microphone) }
                                      },
                                      statusText: microphoneStatusText)
                    }
                    if needs(.fullDiskAccess), let disk = permissions.fullDiskAccess {
                        PermissionRow(.fullDiskAccess, state: disk ? .granted : .needed,
                                      purpose: L("Нужен: %@", who(.fullDiskAccess)),
                                      action: { Permissions.openFullDiskAccess() },
                                      relaunchHint: true,
                                      statusText: disk ? L("Полный доступ к диску есть") : L("Полный доступ к диску: нужен — %@", who(.fullDiskAccess)))
                    }
                    if needs(.automation) {
                        Row(L("Управление Finder (Автоматизация)"), subtitle: L("macOS спросит при первом использовании: %@.", who(.automation)),
                            systemImage: PermissionKind.automation.symbol) {
                            Button(L("Открыть настройки")) { Permissions.open(.automation) }.buttonStyle(.graphite(.secondary, size: .compact))
                        }
                    }
                }
            }

            UpdatesSection()

            HStack(spacing: DS.Space.m) {
                Text(L("Версия %@ (сборка %@) · © Maksym Ruzhynskyi", updater.displayVersion, Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"))
                    .font(DS.Font.manrope(13, .regular, relativeTo: .callout))
                    .foregroundStyle(.dsMute)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: DS.Space.m)
                Button(L("Выйти из Mac Utils")) { NSApp.terminate(nil) }.buttonStyle(.graphite(.ghost))
                Button(L("Проверить сейчас")) { updater.check(install: false, userInitiated: true) }.buttonStyle(.graphite(.primary))
            }
            .padding(.top, DS.Space.s)
        }
    }

    private var needed: [FeaturePermission] { _ = features.enabled; return FeatureGlue.catalog.enabledPermissions }
    private func needs(_ permission: FeaturePermission) -> Bool { needed.contains(permission) }
    /// Кому нужно: названия включённых функций.
    private func who(_ permission: FeaturePermission) -> String {
        FeatureGlue.catalog.enabledFeatures(needing: permission).map(\.title).joined(separator: ", ")
    }

    private var themeBinding: Binding<ThemeMode> {
        Binding(get: { ThemeMode(rawValue: themeRaw) ?? .default },
                set: { ThemeController.set($0) })  // пишет Pref.themeMode; @AppStorage подхватит сам
    }

    /// Подпись под «Темой»: при «Как в системе» — какая тема в macOS сейчас (в этом режиме её и показывает окно).
    private var themeSubtitle: String {
        switch ThemeMode(rawValue: themeRaw) ?? .default {
        case .system: return colorScheme == .dark ? L("Как в macOS (сейчас тёмная)") : L("Как в macOS (сейчас светлая)")
        case .light: return L("Всегда светлая, независимо от macOS")
        case .dark: return L("Всегда тёмная, независимо от macOS")
        }
    }

    private var microphoneState: PermissionState {
        switch permissions.microphone {
        case .granted: return .granted
        case .denied: return .denied
        default: return .needed
        }
    }

    private var microphoneStatusText: String {
        switch permissions.microphone {
        case .granted: return L("Микрофон разрешён")
        case .denied: return L("Микрофон запрещён: нужен записям встреч и записи экрана с микрофоном")
        default: return L("Микрофон: нужен записям встреч и записи экрана с микрофоном")
        }
    }
}

// MARK: - Обновления

struct UpdatesSection: View {
    @ObservedObject private var updater = Updater.shared
    @AppStorage(Pref.updateRepo) private var customRepo = ""

    private var statusText: String {
        switch updater.state {
        case .idle: return ""
        case .checking: return L("Проверяю…")
        case .upToDate: return L("Установлена последняя версия")
        case .available(let version): return L("Доступна версия %@", version)
        case .installing(let version): return L("Устанавливаю %@…", version)
        case .failed(let message): return message
        }
    }

    private var available: Bool {
        if case .available = updater.state { return true }
        return false
    }

    var body: some View {
        GroupLabel(L("Обновления"))
        ListCard {
            Row(L("Версия"), subtitle: updater.displayVersion, systemImage: "shippingbox") {
                Button(L("Что нового и история версий")) { WhatsNewWindowController.shared.show() }
                    .buttonStyle(.graphite(.secondary, size: .compact))
            }
            Row(L("Репозиторий GitHub"), systemImage: "chevron.left.forwardslash.chevron.right") {
                TextField(L("Репозиторий GitHub"), text: $customRepo,
                          prompt: Text(updater.repository.isEmpty ? L("владелец/имя") : updater.repository))
                    .textFieldStyle(.graphite)
                    .labelsHidden()
                    .frame(width: 220)
            }
            if !statusText.isEmpty {
                Row(statusText, systemImage: available ? "arrow.down.circle" : "info.circle", tile: available ? .accent : .neutral) {
                    if available {
                        Button(L("Установить")) { updater.installAvailable() }.buttonStyle(.graphite(.primary, size: .compact))
                    }
                }
            }
        }
        Footnote(L("Новая версия собирается на GitHub при каждом пуше в main. Приложение проверяет релизы раз в 6 часов и само перезапускается после обновления."))
    }
}
