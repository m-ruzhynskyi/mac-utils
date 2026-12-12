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
            Row(L("Клавиатура Mac в Moonlight"), subtitle: L("⌘C ⌘V ⌘Z → Ctrl на ПК, ⌘ — Win. Только когда впереди Moonlight"),
                systemImage: "keyboard") {
                Button(L("Настроить")) { open() }
                    .buttonStyle(.graphite(.secondary, size: .compact))
                Toggle(L("Клавиатура Mac в Moonlight"), isOn: $keysEnabled).toggleStyle(.graphite)
            }
        }
    }
}

/// Строка «Клавиатура Mac в Windows App» (этап ④): небольшой режим поверх родных настроек Windows App, по умолчанию
/// выключен. ⌘C ⌘V ⌘Z Windows App переводит сам — режим только добавляет недостающее (`WindowsAppKeys.table`).
struct WindowsAppKeysRow: View {
    var body: some View {
        ListCard { WindowsAppKeysToggle() }
    }

    static func subtitle(enabled: Bool, running: Bool) -> String { WindowsAppKeysToggle.subtitle(enabled: enabled, running: running) }
}

/// Группа «Windows App» на странице «Windows-ПК» (winapp-hidden-1212): обе настройки Windows App рядом —
/// «Подключаться без окна Windows App» и «Клавиатура Mac в Windows App».
struct WindowsAppSettingsGroup: View {
    var body: some View {
        GroupLabel("Windows App")
        ListCard {
            WindowsAppHiddenToggle()
            WindowsAppKeysToggle()
        }
    }
}

/// «Подключаться без окна Windows App»: «Подключиться» и ⌃⌥⌘R открывают только окно сеанса (`WindowsAppOpener`).
/// По умолчанию выключено; без «Универсального доступа» Windows App открывается как обычно — подпись говорит почему.
struct WindowsAppHiddenToggle: View {
    @AppStorage(Pref.windowsAppHidden) private var enabled = false
    /// Доступ выдают в Системных настройках — проверяем снова, когда Mac Utils возвращается вперёд.
    @State private var accessibility = Permissions.accessibility

    var body: some View {
        ToggleRow(L("Подключаться без окна Windows App"), subtitle: Self.subtitle(enabled: enabled, accessibility: accessibility),
                  systemImage: "macwindow.badge.plus", isOn: $enabled)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                accessibility = Permissions.accessibility
            }
    }

    static func subtitle(enabled: Bool, accessibility: Bool) -> String {
        if enabled, !accessibility { return L("Нужен «Универсальный доступ» для Mac Utils — без него Windows App откроется как обычно") }
        return L("«Подключиться» и ⌃⌥⌘R открывают только окно сеанса: Connection Center не показывается, после сеанса Windows App закрывается сам, если его запустил Mac Utils. Значок Windows App в Dock на время сеанса остаётся")
    }
}

/// «Клавиатура Mac в Windows App» — строка без карточки (для группы «Windows App»).
struct WindowsAppKeysToggle: View {
    @AppStorage(Pref.windowsAppKeys) private var enabled = false
    @ObservedObject private var service = WindowsAppKeysService.shared

    var body: some View {
        ToggleRow(L("Клавиатура Mac в Windows App"), subtitle: Self.subtitle(enabled: enabled, running: service.isRunning),
                  systemImage: "keyboard", isOn: $enabled)
            .onChange(of: enabled) { _, _ in WindowsAppKeysService.shared.sync() }
    }

    static func subtitle(enabled: Bool, running: Bool) -> String {
        if enabled, !running { return L("Нужен «Универсальный доступ» для Mac Utils — тогда заработает") }
        return L("Дополняет режим клавиатуры Mac в Windows App: ⌘S ⌘N ⌘T и другие → Ctrl, ⌘← ⌘→ → Home и End, ⌥← ⌥→ → по словам, ⌘W и ⌘Q закрывают вкладку и программу на ПК, а не Windows App. Только в окне сеанса; ⌘C ⌘V ⌘Z Windows App переводит сам")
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
                        Text(L("Клавиатура Mac в Moonlight"))
                            .font(DS.Font.display)
                            .tracking(DS.Font.tracking(-0.02, size: 26))
                            .foregroundStyle(.dsText)
                            .accessibilityAddTraits(.isHeader)
                        Text(L("Только когда впереди окно Moonlight — в окне и на весь экран. В программах Mac всё как было, «Клавиши Windows» в Moonlight не срабатывают."))
                            .font(DS.Font.body)
                            .foregroundStyle(.dsMute)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: DS.Space.m)
                    Toggle(L("Клавиатура Mac в Moonlight"), isOn: $enabled).toggleStyle(.graphite)
                }
                if enabled, service.loopTripped {
                    ListCard {
                        Row(L("Перехват выключен из-за петли своих событий — перезапустите Mac Utils"),
                            subtitle: L("Mac Utils заметил, что его же замены возвращаются к нему по кругу, и снял перехват. Пришлите журнал."),
                            systemImage: "exclamationmark.triangle", tile: .record) { EmptyView() }
                    }
                } else if enabled {
                    ListCard { AccessibilityStatusRow(running: service.isRunning, readyText: L("Работает, когда впереди Moonlight")) }
                }
                ForEach(MoonlightShortcut.Group.allCases, id: \.self) { group in
                    GroupLabel(group.title)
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
                            Row(L("⌘ отдельно — Win"), subtitle: L("⌘ отдельно и прочие ⌘-сочетания — как есть: «Пуск», Win+E, Win+D"), systemImage: "command") {
                                EmptyView()
                            }
                            Row(L("Остаются на Mac"), subtitle: L("⌘Space, ⌘H, ⌘M и горячие клавиши Mac Utils — на ПК не уходят, их ⌃⌥⇧ тоже. %@ в стриме — спрятать его и вернуться на Mac", PCDesktopCenter.hotKeyTitle),
                                systemImage: "laptopcomputer") { EmptyView() }
                            Row(L("Снимок экрана Mac Utils · %@", HotKeyRegistry.combo(for: .screenshot).title),
                                subtitle: L("Та же клавиша работает и в Moonlight. Картинка — в буфере Mac; на ПК — после связи с %@", PCAppName.current),
                                systemImage: "camera.viewfinder") { EmptyView() }
                        }
                    }
                }
                Footnote(L("Работает по коду клавиши — и в русской, и в украинской раскладке. Язык ввода на ПК как на Mac — после связи с %@.", PCAppName.current))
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
        Row(L("⌘Q — не закрывать Moonlight"), subtitle: L("Закрывает программу Windows, как ⌘Q на Mac, — один раз на нажатие. Без открытой программы откроет окно завершения работы Windows. Стрим не рвётся"), systemImage: "xmark.square") {
            Segmented(selection: Binding(get: { service.quitSendsAltF4 }, set: { service.setQuitSendsAltF4($0) }),
                      options: [(true, L("Alt+F4 на ПК")), (false, L("Ничего"))])
                .disabled(!service.isEnabled(shortcut))
            Toggle(L("⌘Q — не закрывать Moonlight"), isOn: Binding(get: { service.isEnabled(shortcut) }, set: { service.setEnabled(shortcut, $0) }))
                .toggleStyle(.graphite)
        }
    }
}

/// Подписи к заменам (что делает сочетание на ПК).
enum MoonlightKeysCopy {
    static func hint(_ id: String) -> String? {
        switch id {
        case "copy": return L("Копировать. Без Mac Utils уходит как Win+C")
        case "paste": return L("Вставить")
        case "cut": return L("Вырезать")
        case "undo": return L("Отменить")
        case "redo": return L("Повторить")
        case "selectAll": return L("Выделить всё")
        case "save": return L("Сохранить")
        case "find": return L("Найти")
        case "print": return L("Печать")
        case "new": return L("Новое окно или документ")
        case "newTab": return L("Новая вкладка")
        case "close": return L("Закрыть вкладку или окно")
        case "reopenTab": return L("Вернуть закрытую вкладку")
        case "reload": return L("Обновить страницу")
        case "address": return L("Адресная строка браузера")
        case "bold": return L("Жирный")
        case "italic": return L("Курсив")
        case "underline": return L("Подчёркнутый")
        case "link": return L("Вставить ссылку")
        case "comment": return L("Закомментировать строку в редакторе кода")
        case "bookmark": return L("Закладка в браузере")
        case "open": return L("Открыть файл")
        case "zoomIn": return L("Крупнее")
        case "zoomOut": return L("Мельче")
        case "zoomReset": return L("Обычный масштаб")
        case "lineStart": return L("В начало строки; с ⇧ — выделить до начала")
        case "lineEnd": return L("В конец строки; с ⇧ — выделить до конца")
        case "docStart": return L("В начало документа; с ⇧ — выделить")
        case "docEnd": return L("В конец документа; с ⇧ — выделить")
        case "wordLeft": return L("На слово влево; с ⇧ — выделить слово")
        case "wordRight": return L("На слово вправо; с ⇧ — выделить слово")
        case "deleteWord": return L("Стереть слово")
        case "deleteLine": return L("Стереть до начала строки")
        case "lock": return L("Заблокировать ПК")
        case "run": return L("Окно «Выполнить» на ПК. ⌘R — по-прежнему Ctrl+R")
        case "showDesktop": return L("Рабочий стол ПК: свернуть все окна, ещё раз — вернуть. ⌘D — по-прежнему Ctrl+D")
        case "appSwitch": return L("Переключить программы Mac, как обычно: держите ⌘ и жмите Tab. На ПК ничего не уходит")
        case "altTab": return L("Переключить окна Windows. Переключатель Mac Utils в стриме его не трогает")
        case "snip": return L("Снимок области на ПК. ⇧⌘4 — ещё и снимок экрана Mac")
        default: return nil
        }
    }
}
