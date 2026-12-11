import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUAppInputSource
import MUAudio
import MULayoutFix
import MUScreenShare
import MUTextEditor

// MARK: - Раскладка

struct LayoutPage: View {
    @AppStorage(Pref.layoutFix) private var enabled = true
    @AppStorage(Pref.layoutFixSwitchSource) private var switchSource = false
    @AppStorage("layoutFixCyrillic") private var cyrillic = "auto"
    @AppStorage(Pref.layoutFixKeyCode) private var keyCode = LayoutHotKey.commandBracket.keyCode
    @AppStorage(Pref.layoutFixModifiers) private var modifiers = LayoutHotKey.commandBracket.modifiers
    @ObservedObject private var permissions = PermissionsModel.shared
    @ObservedObject private var service = LayoutFix.shared

    private var current: LayoutHotKey { LayoutHotKey(keyCode: keyCode, modifiers: modifiers) }

    var body: some View {
        SettingsPage(.layout, isOn: $enabled, toggleLabel: L("Исправление раскладки")) {
            if enabled {
                ListCard { AccessibilityStatusRow(running: service.isRunning, readyText: L("Исправление раскладки работает")) }
            }
            GroupLabel(L("Горячая клавиша"))
            ListCard {
                Row(L("Перевести"), systemImage: "keyboard") {
                    ShortcutRecorder(hotKey: current, suspend: { LayoutFix.shared.suspendHotKey($0) }, validate: { HotKeyPrefs.shared.problem($0, for: .layoutFix) }) { $0.save() }
                }
                Row(L("Готовые варианты"), systemImage: "list.bullet") {
                    HStack(spacing: DS.Space.s) {
                        ForEach(LayoutHotKey.presets, id: \.title) { preset in
                            Button(preset.title) { preset.save() }
                                .buttonStyle(.graphite(.secondary, size: .compact))
                                .disabled(preset == current)
                        }
                    }
                }
            }
            .disabled(!enabled)
            if enabled && !service.hotKeyRegistered && permissions.accessibility {
                Banner(.warning, title: L("Сочетание %@ занято системой или другим приложением — выберите другое.", current.title))
            }
            if let note = current.conflictNote {
                Footnote(note)
            }
            AppLayoutRulesCard()
            GroupLabel(L("Как пользоваться"))
            ListCard {
                HintRow(keys: current.keys, text: L("Без выделения — последнее набранное слово. С выделением — весь выделенный текст."))
                ToggleRow(L("Переключать раскладку после исправления"), systemImage: "globe", isOn: $switchSource)
                    .disabled(!enabled)
                Row(L("Кириллица"),
                    subtitle: L("Какую раскладку подставлять при переводе с английской: ghbdtn → привет (русская) или ghbdsn → привіт (украинская). Текст кириллицей всегда переводится в английскую."),
                    systemImage: "character") {
                    Picker(L("Кириллица"), selection: $cyrillic) {
                        Text(L("Авто (по включённым раскладкам)")).tag("auto")
                        Text(L("Русская")).tag("russian")
                        Text(L("Украинская")).tag("ukrainian")
                    }
                    .graphitePicker()
                }
                .disabled(!enabled)
            }
            Footnote(L("Повторное нажатие возвращает слово обратно. Клик мышью, стрелки и Enter начинают слово заново. В полях паролей не работает."))
        }
    }
}

/// «Раскладка по программам» в стиле Graphite: то же поведение, что у `AppInputSourceSection` (`Features/AppInputSource`),
/// но строками карточки вместо `Form`.
private struct AppLayoutRulesCard: View {
    @AppStorage(Pref.appInputSource) private var enabled = true
    @AppStorage(Pref.appInputRemember) private var remember = true
    @ObservedObject private var service = AppInputSource.shared
    @State private var newApp = ""

    private var runningApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    private func appName(_ bundleID: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundleID
    }

    var body: some View {
        GroupLabel(L("Раскладка по программам"))
        ListCard {
            ToggleRow(L("Переключать раскладку при смене программы"), systemImage: "arrow.left.arrow.right", isOn: $enabled)
            ToggleRow(L("Запоминать последнюю раскладку в каждой программе"),
                      subtitle: L("Например: в Telegram была русская, в Терминале — английская. Переключитесь один раз — дальше Mac Utils сделает это сам. Правило ниже важнее запомненного."),
                      systemImage: "memories", isOn: $remember)
                .disabled(!enabled)
            ForEach(service.rules.keys.sorted(), id: \.self) { bundleID in
                AppRow(appName(bundleID), bundleID: bundleID) {
                    Picker("", selection: Binding(
                        get: { service.rules[bundleID] ?? "" },
                        set: { service.setRule(bundleID, sourceID: $0) })) {
                        ForEach(service.sources) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 200)
                    IconButton(L("Удалить правило"), systemImage: "minus", compact: true) { service.setRule(bundleID, sourceID: nil) }
                }
            }
            Row(L("Добавить правило для"), systemImage: "plus.app") {
                Picker(L("Добавить правило для"), selection: $newApp) {
                    Text(L("Выберите программу…")).tag("")
                    ForEach(runningApps, id: \.bundleIdentifier) { app in
                        Text(app.localizedName ?? app.bundleIdentifier ?? "").tag(app.bundleIdentifier ?? "")
                    }
                }
                .graphitePicker()
                Button(L("Добавить")) {
                    guard !newApp.isEmpty, let first = AppInputSource.currentSourceID() ?? service.sources.first?.id else { return }
                    service.setRule(newApp, sourceID: first)
                    newApp = ""
                }
                .buttonStyle(.graphite(.primary, size: .compact))
                .disabled(newApp.isEmpty)
            }
            if !service.remembered.isEmpty {
                Row(L("Запомнено программ: %lld", service.remembered.count), systemImage: "tray.full") {
                    Button(L("Забыть")) { service.forgetRemembered() }.buttonStyle(.graphite(.secondary, size: .compact))
                }
            }
        }
        .onAppear { service.sync() }
    }
}
