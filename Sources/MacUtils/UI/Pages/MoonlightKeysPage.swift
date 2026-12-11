import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUMoonlightKeys

// MARK: - Windows-ПК → Клавиатура Mac в Moonlight

/// Строка «Клавиатура Mac в Moonlight» на странице «Windows-ПК» (`PCPage`, рядом с MU Link): «Настроить» открывает подстраницу.
struct MoonlightKeysRow: View {
    @AppStorage(Pref.moonlightKeys) private var keysEnabled = true
    let open: () -> Void

    var body: some View {
        ListCard {
            Row("Клавиатура Mac в Moonlight", subtitle: "⌘C ⌘V ⌘Z → Ctrl на ПК, ⌘ — Win. Только когда впереди Moonlight",
                systemImage: "keyboard") {
                Button("Настроить") { open() }
                    .buttonStyle(.graphite(.secondary, size: .compact))
                Toggle("Клавиатура Mac в Moonlight", isOn: $keysEnabled).toggleStyle(.graphite)
            }
        }
    }
}

/// Строка «Клавиатура Mac в Windows App» (этап ④): небольшой режим поверх родных настроек Windows App, по умолчанию
/// выключен. ⌘C ⌘V ⌘Z Windows App переводит сам — режим только добавляет недостающее (`WindowsAppKeys.table`).
struct WindowsAppKeysRow: View {
    @AppStorage(Pref.windowsAppKeys) private var enabled = false
    @ObservedObject private var service = WindowsAppKeysService.shared

    var body: some View {
        ListCard {
            ToggleRow(L("Клавиатура Mac в Windows App"), subtitle: Self.subtitle(enabled: enabled, running: service.isRunning),
                      systemImage: "keyboard", isOn: $enabled)
        }
        .onChange(of: enabled) { _, _ in WindowsAppKeysService.shared.sync() }
    }

    static func subtitle(enabled: Bool, running: Bool) -> String {
        if enabled, !running { return L("Нужен «Универсальный доступ» для Mac Utils — тогда заработает") }
        return L("Дополняет режим клавиатуры Mac в Windows App: ⌘S ⌘N ⌘T и другие → Ctrl, ⌘← ⌘→ → Home и End, ⌥← ⌥→ → по словам. Только в окне сеанса; ⌘C ⌘V ⌘Z Windows App переводит сам")
    }
}

/// Подстраница «Клавиатура Mac в Moonlight» (макет «Клавиатура»): каждая замена из утверждённой таблицы выключается.
struct MoonlightKeysPage: View {
    let back: () -> Void
    @AppStorage(Pref.moonlightKeys) private var enabled = true
    @ObservedObject private var service = MoonlightKeysService.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.section) {
                Button { back() } label: {
                    Label(SettingsSection.pc.title, systemImage: "chevron.left")
                }
                .buttonStyle(.graphite(.ghost, size: .compact))
                // Шапка подстраницы — как у страницы (плитка, заголовок, подзаголовок, переключатель), со своим заголовком.
                HStack(alignment: .top, spacing: 14) {
                    HeaderTile(systemImage: "keyboard")
                    VStack(alignment: .leading, spacing: DS.Space.xxs) {
                        Text("Клавиатура Mac в Moonlight")
                            .font(DS.Font.display)
                            .tracking(DS.Font.tracking(-0.02, size: 26))
                            .foregroundStyle(.dsText)
                            .accessibilityAddTraits(.isHeader)
                        Text("Только когда впереди окно Moonlight — в окне и на весь экран. В программах Mac всё как было, «Клавиши Windows» в Moonlight не срабатывают.")
                            .font(DS.Font.body)
                            .foregroundStyle(.dsMute)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: DS.Space.m)
                    Toggle("Клавиатура Mac в Moonlight", isOn: $enabled).toggleStyle(.graphite)
                }
                if enabled, service.loopTripped {
                    ListCard {
                        Row("Перехват выключен из-за петли своих событий — перезапустите Mac Utils",
                            subtitle: "Mac Utils заметил, что его же замены возвращаются к нему по кругу, и снял перехват. Пришлите журнал.",
                            systemImage: "exclamationmark.triangle", tile: .record) { EmptyView() }
                    }
                } else if enabled {
                    ListCard { AccessibilityStatusRow(running: service.isRunning, readyText: "Работает, когда впереди Moonlight") }
                }
                ForEach(MoonlightShortcut.Group.allCases, id: \.self) { group in
                    GroupLabel(group.rawValue)
                    ListCard {
                        ForEach(MoonlightShortcut.all.filter { $0.group == group }) { shortcut in
                            if shortcut.id == "quit" {
                                QuitRow(shortcut: shortcut, service: service)
                            } else {
                                ToggleRow(shortcut.title, subtitle: MoonlightKeysCopy.hint(shortcut.id), isOn: Binding(
                                    get: { service.isEnabled(shortcut) }, set: { service.setEnabled(shortcut, $0) }))
                            }
                        }
                        if group == .system {
                            Row("⌘ отдельно — Win", subtitle: "⌘ отдельно и прочие ⌘-сочетания — как есть: «Пуск», Win+E, Win+D", systemImage: "command") {
                                EmptyView()
                            }
                            Row("Остаются на Mac", subtitle: "⌘Space, ⌘H, ⌘M и горячие клавиши Mac Utils — на ПК не уходят, их ⌃⌥⇧ тоже. \(PCDesktopCenter.hotKeyTitle) в стриме — спрятать его и вернуться на Mac",
                                systemImage: "laptopcomputer") { EmptyView() }
                            Row("Снимок экрана Mac Utils · \(HotKeyRegistry.combo(for: .screenshot).title)",
                                subtitle: "Та же клавиша работает и в Moonlight. Картинка — в буфере Mac; на ПК — после связи с \(PCAppName.current)",
                                systemImage: "camera.viewfinder") { EmptyView() }
                        }
                    }
                }
                Footnote("Работает по коду клавиши — и в русской, и в украинской раскладке. Язык ввода на ПК как на Mac — после связи с \(PCAppName.current).")
            }
            .padding(.vertical, DS.Space.pageVertical)
            .padding(.horizontal, DS.Space.pageHorizontal)
            .frame(maxWidth: DS.Size.contentMaxWidth + 2 * DS.Space.pageHorizontal, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color.dsBg)
    }
}

/// ⌘Q в окне стрима: не закрывать Moonlight — «Alt+F4 на ПК» (по умолчанию) или «Ничего»; выключено — ⌘Q как есть.
private struct QuitRow: View {
    let shortcut: MoonlightShortcut
    @ObservedObject var service: MoonlightKeysService

    var body: some View {
        Row("⌘Q — не закрывать Moonlight", subtitle: "Закрывает программу Windows, как ⌘Q на Mac, — один раз на нажатие. Без открытой программы откроет окно завершения работы Windows. Стрим не рвётся", systemImage: "xmark.square") {
            Segmented(selection: Binding(get: { service.quitSendsAltF4 }, set: { service.setQuitSendsAltF4($0) }),
                      options: [(true, "Alt+F4 на ПК"), (false, "Ничего")])
                .disabled(!service.isEnabled(shortcut))
            Toggle("⌘Q — не закрывать Moonlight", isOn: Binding(get: { service.isEnabled(shortcut) }, set: { service.setEnabled(shortcut, $0) }))
                .toggleStyle(.graphite)
        }
    }
}

/// Подписи к заменам (что делает сочетание на ПК).
enum MoonlightKeysCopy {
    static func hint(_ id: String) -> String? {
        switch id {
        case "copy": return "Копировать. Без Mac Utils уходит как Win+C"
        case "paste": return "Вставить"
        case "cut": return "Вырезать"
        case "undo": return "Отменить"
        case "redo": return "Повторить"
        case "selectAll": return "Выделить всё"
        case "save": return "Сохранить"
        case "find": return "Найти"
        case "print": return "Печать"
        case "new": return "Новое окно или документ"
        case "newTab": return "Новая вкладка"
        case "close": return "Закрыть вкладку или окно"
        case "reopenTab": return "Вернуть закрытую вкладку"
        case "reload": return "Обновить страницу"
        case "address": return "Адресная строка браузера"
        case "bold": return "Жирный"
        case "italic": return "Курсив"
        case "underline": return "Подчёркнутый"
        case "link": return "Вставить ссылку"
        case "comment": return "Закомментировать строку в редакторе кода"
        case "bookmark": return "Закладка в браузере"
        case "open": return "Открыть файл"
        case "zoomIn": return "Крупнее"
        case "zoomOut": return "Мельче"
        case "zoomReset": return "Обычный масштаб"
        case "lineStart": return "В начало строки; с ⇧ — выделить до начала"
        case "lineEnd": return "В конец строки; с ⇧ — выделить до конца"
        case "docStart": return "В начало документа; с ⇧ — выделить"
        case "docEnd": return "В конец документа; с ⇧ — выделить"
        case "wordLeft": return "На слово влево; с ⇧ — выделить слово"
        case "wordRight": return "На слово вправо; с ⇧ — выделить слово"
        case "deleteWord": return "Стереть слово"
        case "deleteLine": return "Стереть до начала строки"
        case "lock": return "Заблокировать ПК"
        case "run": return "Окно «Выполнить» на ПК. ⌘R — по-прежнему Ctrl+R"
        case "showDesktop": return "Рабочий стол ПК: свернуть все окна, ещё раз — вернуть. ⌘D — по-прежнему Ctrl+D"
        case "appSwitch": return "Переключить программы Mac, как обычно: держите ⌘ и жмите Tab. На ПК ничего не уходит"
        case "altTab": return "Переключить окна Windows. Переключатель Mac Utils в стриме его не трогает"
        case "snip": return "Снимок области на ПК. ⇧⌘4 — ещё и снимок экрана Mac"
        default: return nil
        }
    }
}
