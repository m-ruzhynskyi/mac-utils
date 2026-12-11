import AppKit
import MUCore
import MUDesign

/// Меню текстового редактора в строке меню: «Файл / Правка / Поиск / Вид / Кодировка / Синтаксис».
/// Пункты, которым нужна вкладка, идут по цепочке ответчиков к `EditorWindowController` (делегат окна редактора)
/// и недоступны в других окнах; «Новый», «Открыть» и «Недавние» открывают редактор откуда угодно.
@MainActor
package enum EditorMenus {
    private static let actions = EditorMenuActions()
    private typealias C = EditorWindowController

    private static func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command,
                             tag: Int = 0, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = tag
        item.target = target
        return item
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        for child in items { menu.addItem(child) }
        item.submenu = menu
        return item
    }

    private static func key(_ function: Int) -> String { String(Character(UnicodeScalar(UInt16(function))!)) }

    package static func file() -> NSMenuItem {
        let recent = NSMenuItem(title: L("Открыть недавние"), action: nil, keyEquivalent: "")
        let recentMenu = NSMenu(title: L("Открыть недавние"))
        recentMenu.delegate = actions
        recent.submenu = recentMenu
        return submenu(L("Файл"), [
            item(L("Новый документ"), #selector(EditorMenuActions.newDocument), "n", target: actions),
            item(L("Открыть…"), #selector(EditorMenuActions.open), "o", target: actions),
            recent,
            .separator(),
            item(L("Сохранить"), #selector(C.editorSave(_:)), "s"),
            item(L("Сохранить как…"), #selector(C.editorSaveAs(_:)), "s", [.command, .shift]),
            .separator(),
            item(L("Закрыть вкладку"), #selector(C.editorCloseTab(_:)), "w"),
        ])
    }

    package static func addEditItems(to menu: NSMenu) {
        menu.addItem(.separator())
        menu.addItem(item(L("Дублировать строку"), #selector(C.editorDuplicateLine(_:)), "d"))
        menu.addItem(item(L("Удалить строку"), #selector(C.editorDeleteLine(_:)), "k", [.command, .shift]))
        menu.addItem(item(L("Строку вверх"), #selector(C.editorMoveLineUp(_:)), String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), .option))
        menu.addItem(item(L("Строку вниз"), #selector(C.editorMoveLineDown(_:)), String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)), .option))
        menu.addItem(submenu(L("Регистр"), [
            item(L("ВЕРХНИЙ РЕГИСТР"), #selector(C.editorUppercase(_:)), "u", [.command, .shift]),
            item(L("нижний регистр"), #selector(C.editorLowercase(_:)), "u", [.command, .shift, .option]),
            item(L("Как в предложении"), #selector(C.editorSentenceCase(_:))),
        ]))
        menu.addItem(item(L("Удалить хвостовые пробелы"), #selector(C.editorTrimTrailing(_:))))
        menu.addItem(item(L("Добавить курсор выше"), #selector(C.editorAddCaretAbove(_:)), String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)),
                          [.control, .shift]))
        menu.addItem(item(L("Добавить курсор ниже"), #selector(C.editorAddCaretBelow(_:)), String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)),
                          [.control, .shift]))
        menu.addItem(submenu(L("Строки"), [
            item(L("Сортировать А → Я"), #selector(C.editorSortAscending(_:))),
            item(L("Сортировать Я → А"), #selector(C.editorSortDescending(_:))),
            item(L("Сортировать без учёта регистра"), #selector(C.editorSortCaseInsensitive(_:))),
            .separator(),
            item(L("Удалить повторы"), #selector(C.editorRemoveDuplicates(_:))),
            item(L("Удалить повторы без учёта регистра"), #selector(C.editorRemoveDuplicatesCaseInsensitive(_:))),
            .separator(),
            item(L("Табы → пробелы"), #selector(C.editorTabsToSpaces(_:))),
            item(L("Пробелы → табы"), #selector(C.editorSpacesToTabs(_:))),
        ]))
        menu.addItem(.separator())
        menu.addItem(item(L("Убрать значения $"), #selector(C.editorRemoveValues(_:))))
    }

    package static func trailing() -> [NSMenuItem] {
        let reopen = TextEncoding.Group.allCases.flatMap { group -> [NSMenuItem] in
            [NSMenuItem.sectionHeader(title: group.title)] + TextEncoding.allCases.enumerated().filter { $0.element.group == group }.map {
                item($0.element.title, #selector(C.editorReopen(_:)), tag: $0.offset)
            }
        }
        let convert = TextEncoding.Group.allCases.flatMap { group -> [NSMenuItem] in
            [NSMenuItem.sectionHeader(title: group.title)] + TextEncoding.allCases.enumerated().filter { $0.element.group == group }.map {
                item($0.element.title, #selector(C.editorConvert(_:)), tag: $0.offset)
            }
        }
        return [
            submenu(L("Поиск"), [
                item(L("Найти…"), #selector(C.editorFind(_:)), "f"),
                item(L("Найти и заменить…"), #selector(C.editorReplace(_:)), "f", [.command, .option]),
                item(L("Найти далее"), #selector(C.editorFindNext(_:)), "g"),
                item(L("Найти ранее"), #selector(C.editorFindPrevious(_:)), "g", [.command, .shift]),
                item(L("Найти в папке…"), #selector(C.editorFindInFolder(_:)), "f", [.command, .shift]),
                .separator(),
                item(L("Перейти к строке…"), #selector(C.editorGoToLine(_:)), "l"),
                .separator(),
                submenu(L("Закладки"), [
                    item(L("Поставить или снять"), #selector(C.editorToggleBookmark(_:)), Self.key(NSF2FunctionKey)),
                    item(L("Следующая"), #selector(C.editorNextBookmark(_:)), Self.key(NSF2FunctionKey), []),
                    item(L("Предыдущая"), #selector(C.editorPreviousBookmark(_:)), Self.key(NSF2FunctionKey), .shift),
                    .separator(),
                    item(L("Удалить все закладки"), #selector(C.editorClearBookmarks(_:))),
                ]),
            ]),
            submenu(L("Вид"), [
                item(L("Код"), #selector(C.editorShowCode(_:))),
                item(L("Документ"), #selector(C.editorToggleDocument(_:)), "d", [.command, .shift]),
                .separator(),
                item(L("Перенос строк"), #selector(C.editorToggleWrap(_:))),
                item(L("Невидимые символы"), #selector(C.editorToggleInvisibles(_:)), "i", [.command, .option]),
                item(L("Парные скобки"), #selector(C.editorToggleBrackets(_:))),
                item(L("Проверка орфографии в «Документе»"), #selector(C.editorToggleSpelling(_:))),
                item(L("Автозамена в «Документе» («--» → «—», «ёлочки»)"), #selector(C.editorToggleAutocorrect(_:))),
                .separator(),
                item(L("Крупнее"), #selector(C.editorZoomIn(_:)), "="),
                item(L("Мельче"), #selector(C.editorZoomOut(_:)), "-"),
                item(L("Обычный размер"), #selector(C.editorZoomReset(_:)), "0"),
                .separator(),
                item(L("Панель «Знаки $»"), #selector(C.editorToggleDollarPanel(_:)), "4", [.command, .option]),
                .separator(),
                item(L("Следующая вкладка"), #selector(C.editorNextTab(_:)), "]", [.command, .shift]),
                item(L("Предыдущая вкладка"), #selector(C.editorPreviousTab(_:)), "[", [.command, .shift]),
            ]),
            submenu(L("Кодировка"), [
                submenu(L("Открыть заново в"), reopen),
                submenu(L("Преобразовать в"), convert),
                .separator(),
                NSMenuItem.sectionHeader(title: L("Перевод строки")),
            ] + LineEnding.allCases.enumerated().map {
                item("\($0.element.title) — \($0.element.detail)", #selector(C.editorLineEnding(_:)), tag: $0.offset)
            }),
            submenu(L("Синтаксис"), EditorLanguage.allCases.enumerated().map {
                item($0.element.title, #selector(C.editorLanguage(_:)), tag: $0.offset)
            }),
        ]
    }
}

@MainActor
private final class EditorMenuActions: NSObject, NSMenuDelegate, NSMenuItemValidation {
    @objc package func newDocument() { EditorWindowController.shared.newDocument() }
    /// «Файл → Открыть…» из окна плеера — видео в плеер (⌘O с клавиатуры плеер перехватывает раньше меню).
    @objc package func open() {
        if AppRouter.shared.playerIsKey() { AppRouter.shared.openPlayerPanel() } else { EditorWindowController.shared.openPanel() }
    }

    @objc package func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            // Файла больше нет — убираем из списка.
            EditorRecent.remove(url)
            Feedback.beep()
            return
        }
        EditorWindowController.shared.open([url])
    }

    @objc package func clearRecent() { EditorRecent.clear() }

    package func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(clearRecent) ? !EditorRecent.paths.isEmpty : true
    }

    /// «Открыть недавние» собирается при каждом открытии: несуществующие файлы — серым.
    package func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for url in EditorRecent.urls {
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
            if !FileManager.default.fileExists(atPath: url.path) {
                item.attributedTitle = NSAttributedString(string: L("%@ — файл не найден", url.lastPathComponent),
                                                          attributes: [.foregroundColor: NSColor.disabledControlTextColor])
            }
            menu.addItem(item)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: L("Очистить меню"), action: #selector(clearRecent), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
    }
}
