import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MUCore
import MUDesign
import MUHiddenScreen

// MARK: - Скрытый экран

struct HiddenScreenPage: View {
    @StateObject private var store: HiddenScreenStore
    @AppStorage(HiddenScreenUI.alwaysOnTopKey) private var alwaysOnTop = false
    @AppStorage(HiddenScreenUI.dockAwayKey) private var dockAway = true
    @State private var checks: [PreCallCheck]

    /// `controller` и `checks` задаются для снимков и тестов; в приложении — живой движок и чтение системы.
    init(controller: HiddenScreenControlling? = nil, checks: [PreCallCheck]? = nil) {
        _store = StateObject(wrappedValue: HiddenScreenStore(controller ?? MainActor.assumeIsolated { HiddenScreenUI.controller }))
        _checks = State(initialValue: checks ?? PreCallProbe.run())
    }

    var body: some View {
        let state = store.state
        SettingsPage(.hiddenScreen, isOn: Binding(get: { state.isEnabled }, set: { store.controller.setEnabled($0) }),
                     toggleLabel: L("Скрытый экран")) {
            GroupLabel(L("Программы"))
            ListCard {
                ForEach(state.apps) { app in
                    AppRow(app.name, subtitle: HiddenScreenRules.appSubtitle(app, enabled: state.isEnabled), bundleID: app.bundleID) {
                        IconButton(L("Убрать «%@»", app.name), systemImage: "minus.circle", compact: true) {
                            store.controller.removeApp(app.bundleID)
                        }
                    }
                }
                Row(L("Добавить программу"), subtitle: L("Любая программа, которую не нужно показывать в звонке"), systemImage: "plus") {
                    Button(L("+ Добавить программу")) { HiddenScreenAppPicker.choose { store.controller.addApp(bundleID: $0.bundleID, name: $0.name) } }
                        .buttonStyle(.graphite(.secondary, size: .compact))
                }
            }
            GroupLabel(L("Клавиши"))
            ListCard {
                HotKeyRecorderRow(action: .hiddenScreen, title: L("Включить и выключить"))
                HotKeyRecorderRow(action: .hiddenScreenWindow, title: L("Показать или спрятать окно ИИ"))
                ToggleRow(L("Окно ИИ поверх всех окон"),
                          subtitle: alwaysOnTop ? L("Не закрывается другими программами, пока вы в звонке")
                              : L("Обычное окно: другие окна его перекрывают, щелчок по нему поднимает"),
                          systemImage: "square.3.layers.3d.top.filled", isOn: $alwaysOnTop)
                // Связь с подсказчиком: его панели тоже нет в демонстрации.
                Row(L("Подсказчик на встрече"), subtitle: L("Слушает звонок и подсказывает ответы в панели, которой тоже нет в демонстрации"),
                    systemImage: SettingsSection.copilot.symbol) {
                    HStack(spacing: DS.Space.s) {
                        Keycap(action: .copilot)
                        Button(L("Открыть")) { SettingsWindowController.shared.show(section: .copilot) }
                            .buttonStyle(.graphite(.secondary, size: .compact))
                    }
                }
            }
            GroupLabel(L("Перед звонком"))
            ListCard {
                ToggleRow(L("Убирать Dock с экрана в звонке"),
                          subtitle: L("Пока скрытый экран включён, курсор не доходит до края с Dock — Dock со значками ИИ не выезжает. Нужно автоскрытие Dock"),
                          systemImage: "dock.rectangle", isOn: $dockAway)
                ForEach(checks) { check in
                    FeatureStatusRow(tone: check.level == .ok ? .success : .warning, label: check.title, detail: check.detail,
                                     actions: check.action.map { act in [StatusAction(title: L("Открыть настройки")) { HiddenScreenSettingsLinks.open(act) }] } ?? [])
                }
            }
            Footnote(L("Выключили скрытый экран — окна Claude и ChatGPT возвращаются на ваш экран туда, где были."))
        }
        .onAppear { checks = checks.isEmpty ? PreCallProbe.run() : checks }
        .onChange(of: dockAway) { _, _ in checks = PreCallProbe.run() }
    }
}

/// Строка записи одного сочетания на странице функции.
struct HotKeyRecorderRow: View {
    let action: HotKeyAction
    let title: String
    @ObservedObject private var center = HotKeyCenter.shared

    var body: some View {
        Row(title, systemImage: "keyboard") {
            ShortcutRecorder(hotKey: HotKeyRegistry.combo(for: action),
                             suspend: { $0 ? center.suspend(id: action.hotKeyID) : center.resume(id: action.hotKeyID) },
                             validate: { HotKeyPrefs.shared.problem($0, for: action) }) {
                HotKeyRegistry.setCombo($0, for: action)
                center.reapply(id: action.hotKeyID)
            }
        }
    }
}

/// Ссылки на панели «Системных настроек»: только открытие, ничего не меняется.
enum HiddenScreenSettingsLinks {
    static func open(_ action: PreCallCheck.Action) {
        let url: String
        switch action {
        case .openNotificationSettings: url = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        case .openSoundSettings: url = "x-apple.systempreferences:com.apple.Sound-Settings.extension"
        }
        if let url = URL(string: url) { NSWorkspace.shared.open(url) }
    }
}

/// Выбор программы для скрытия: обычная панель открытия на /Applications.
enum HiddenScreenAppPicker {
    static func choose(_ done: @escaping (_ app: (bundleID: String, name: String)) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        panel.prompt = L("Добавить")
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? url.deletingPathExtension().lastPathComponent
        done((id, name))
    }
}
