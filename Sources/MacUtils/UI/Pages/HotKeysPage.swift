import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUAudio
import MUWindowSnap
import MUScreenShare
import MUTextEditor
import MUFeatureCatalog

/// Что показать о сочетании: работает, выключено, занято, совпадает с другим.
struct HotKeyStatus: Equatable {
    enum Level { case ok, off, warning, error }
    let level: Level
    let text: String

    /// Кому «Открыть Finder» уступил своё сочетание.
    static var finderOwner: HotKeyAction? {
        HotKeyRegistry.yieldsTo(.openFinder, allowed: { FeatureGlue.catalog.allowsHotKey($0.hotKeyID) })
    }

    @MainActor
    static func of(_ action: HotKeyAction, combo: LayoutHotKey, entries: [HotKeyRegistry.Entry], center: HotKeyCenter) -> HotKeyStatus {
        if action == .featureSearch, let owner = HotKeyRegistry.featureSearchOwner() {
            return HotKeyStatus(level: .warning, text: L("%@ уже у «%@» — поиск функций не работает, выберите ему другое", combo.title, owner.title))
        }
        if action == .openFinder {
            if !HotKeyRegistry.isSwitchedOn(action) { return HotKeyStatus(level: .off, text: L("Функция выключена")) }
            if let owner = finderOwner {
                return HotKeyStatus(level: .warning, text: L("%@ уже у «%@» — Finder не открывается, выберите другое", combo.title, owner.title))
            }
        }
        let duplicates = HotKeyConflicts.duplicates(of: combo, excluding: .action(action), in: entries)
        if let other = duplicates.first {
            return HotKeyStatus(level: .error, text: L("Совпадает с «%@» — одно из двух не сработает", other.title))
        }
        if center.failures[action.hotKeyID] != nil {
            return HotKeyStatus(level: .error, text: L("Занято системой или другой программой — выберите другое"))
        }
        let system = HotKeyConflicts.system(combo)
        if !center.isRequested(id: action.hotKeyID) {
            return HotKeyStatus(level: .off, text: system.map { L("Функция выключена · перекроет: %@", $0) } ?? L("Функция выключена"))
        }
        if let system { return HotKeyStatus(level: .warning, text: L("Работает, но перекрывает: %@", system)) }
        return HotKeyStatus(level: .ok, text: L("Работает"))
    }

    var color: Color {
        switch level {
        case .ok: return .green
        case .off: return .secondary
        case .warning: return .orange
        case .error: return .red
        }
    }

    var symbol: String {
        switch level {
        case .ok: return "checkmark.circle.fill"
        case .off: return "minus.circle"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }
}

struct HotKeysPage: View {
    @ObservedObject private var prefs = HotKeyPrefs.shared
    @ObservedObject private var center = HotKeyCenter.shared
    @AppStorage(Pref.windowSnap) private var windowSnap = true
    @AppStorage(Pref.finderHotKey) private var finderHotKey = true
    @AppStorage(Pref.windowSnapModifier) private var snapModifier = WindowSnapModifier.controlOption.rawValue

    /// Сочетания выключенных функций не показываются и не считаются занятыми (каталог «Функции»).
    @ObservedObject private var features = FeatureGlue.model

    private var shown: [HotKeyAction] { HotKeyAction.allCases.filter { FeatureGlue.catalog.allowsHotKey($0.hotKeyID) } }

    var body: some View {
        let entries = prefs.entries().filter {
            if case .action(let action) = $0.owner { return FeatureGlue.catalog.allowsHotKey(action.hotKeyID) }
            return true
        }
        let shown = self.shown
        let problems = shown.filter {
            HotKeyStatus.of($0, combo: HotKeyRegistry.combo(for: $0), entries: entries, center: center).level == .error
        }
        SettingsPage(.hotKeys) {
            Footnote(L("Нажмите на сочетание и введите новое (нужен ⌘, ⌥ или ⌃; Esc — отмена). Сочетание, уже занятое другой функцией Mac Utils, не сохранится."))
            if !problems.isEmpty {
                Banner(.danger, title: L("Не работают: %@", problems.map(\.title).joined(separator: ", ")))
            }
            GroupLabel(L("Сочетания"))
            ListCard {
                ForEach(shown) { action in
                    HotKeyActionRow(action: action, entries: entries)
                }
            }
            if HotKeyAction.allCases.contains(where: { HotKeyRegistry.isCustomized($0) }) {
                HStack {
                    Spacer()
                    Button(L("Вернуть все по умолчанию")) {
                        for action in HotKeyAction.allCases {
                            HotKeyRegistry.reset(action)
                            HotKeyCenter.shared.reapply(id: action.hotKeyID)
                        }
                    }
                    .buttonStyle(.graphite(.secondary))
                }
            }
            GroupLabel("Finder")
            ListCard {
                ToggleRow(L("Открывать Finder сочетанием %@", HotKeyRegistry.combo(for: .openFinder).title),
                          subtitle: L("Новое окно Finder, как Win+E в Windows"), systemImage: "folder", isOn: $finderHotKey)
            }
            if !HotKeyRegistry.isCustomized(.openFinder), HotKeyStatus.finderOwner == nil {
                Footnote(L("Пока включено, ⌘E не доходит до других программ: не сработают поиск выделенного, экспорт и «Извлечь» диск в Finder. Мешает — выберите выше другое сочетание или выключите. В Moonlight, MU Stream, Windows App и нашем текстовом редакторе ⌘E работает как раньше."))
            }
            GroupLabel(L("Раскладка окон"))
            ListCard {
                Row(L("Модификатор"), systemImage: "command") {
                    Picker(L("Модификатор"), selection: $snapModifier) {
                        ForEach(WindowSnapModifier.allCases) { Text(L("%@ + клавиша", $0.symbols)).tag($0.rawValue) }
                    }
                    .graphitePicker()
                }
                let modifier = WindowSnapModifier(rawValue: snapModifier) ?? .controlOption
                ForEach(WindowTiler.bindings, id: \.label) { binding in
                    let combo = LayoutHotKey(keyCode: binding.keyCode, modifiers: modifier.carbon)
                    let clash = HotKeyConflicts.duplicates(of: combo, excluding: .windowSnap(binding.title), in: entries).first
                    Row(binding.title, subtitle: clash != nil && windowSnap ? L("Совпадает с «%@»", clash!.title) : nil) {
                        if clash != nil && windowSnap {
                            Image(systemName: DS.Tone.danger.symbol).foregroundStyle(DS.Tone.danger.text).accessibilityHidden(true)
                        }
                        Keycap(combo)
                    }
                }
            }
            .disabled(!windowSnap)
            if !windowSnap {
                Footnote(L("Раскладка окон выключена — эти сочетания сейчас не действуют."))
            }
            GroupLabel(L("Другие клавиши"))
            Card {
                Text(L("Удерживание ⌘ — шпаргалка, ⌘Tab — переключатель приложений, ⌘X/⌘V в Finder — перенос файлов. Их меняют в разделах «Шпаргалка», «Переключатель приложений» и «Вырезать и вставить»."))
                    .font(DS.Font.body).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
            }
            ShortcutsLinksBlock()
        }
    }
}

/// Строка сочетания: название (переход в раздел функции), состояние, запись сочетания и «по умолчанию».
struct HotKeyActionRow: View {
    let action: HotKeyAction
    let entries: [HotKeyRegistry.Entry]
    @ObservedObject private var center = HotKeyCenter.shared

    private func tone(_ level: HotKeyStatus.Level) -> DS.Tone {
        switch level {
        case .ok: return .success
        case .off: return .neutral
        case .warning: return .warning
        case .error: return .danger
        }
    }

    var body: some View {
        let combo = HotKeyRegistry.combo(for: action)
        let status = HotKeyStatus.of(action, combo: combo, entries: entries, center: center)
        RowContainer(action.title, subtitle: status.text) {
            Button {
                NotificationCenter.default.post(name: .openSettingsSection, object: action.section)
            } label: {
                RowTile(systemImage: action.section.symbol)
            }
            .buttonStyle(PressScaleStyle())
            .help(L("Открыть раздел «%@»", action.section.title))
            .accessibilityLabel(L("Открыть раздел «%@»", action.section.title))
        } trailing: {
            if status.level == .warning || status.level == .error {
                Image(systemName: status.symbol).foregroundStyle(tone(status.level).text).accessibilityHidden(true)
            }
            ShortcutRecorder(hotKey: combo,
                             suspend: { $0 ? center.suspend(id: action.hotKeyID) : center.resume(id: action.hotKeyID) },
                             validate: { HotKeyPrefs.shared.problem($0, for: action) }) {
                HotKeyRegistry.setCombo($0, for: action)
                HotKeyCenter.shared.reapply(id: action.hotKeyID)
            }
            IconButton(L("По умолчанию: %@", action.defaultCombo.title), systemImage: "arrow.uturn.backward", compact: true) {
                HotKeyRegistry.reset(action)
                HotKeyCenter.shared.reapply(id: action.hotKeyID)
            }
            .opacity(HotKeyRegistry.isCustomized(action) ? 1 : 0)
            .disabled(!HotKeyRegistry.isCustomized(action))
        }
    }
}
