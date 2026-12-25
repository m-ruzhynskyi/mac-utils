import Foundation
import MUCore


// MARK: - Группы боковой панели

/// Группы разделов в боковой панели настроек — они же категории каталога «Функции» (`.audit/features-catalog-1209/concept.md`).
/// Порядок `SettingsSection.allCases` не меняется: на нём держатся сохранённые вкладки панели; порядок показа задаёт `sections`.
package enum SettingsGroup: String, CaseIterable, Identifiable {
    case general, capture, windowsInput, files, system, media, calls, focus, ai, remote, special, decor

    package var id: String { rawValue }

    /// Название группы; в боковой панели показывается капсом.
    package var title: String {
        switch self {
        case .general: return L("Основное")
        case .capture: return L("Снимки и запись")
        case .windowsInput: return L("Окна и клавиатура")
        case .files: return L("Файлы")
        case .system: return L("Система")
        case .media: return L("Звук и медиа")
        case .calls: return L("Звонки и показ")
        case .focus: return L("Сосредоточение")
        case .ai: return L("ИИ")
        case .remote: return L("Удалённый доступ")
        case .special: return L("Особое")
        case .decor: return L("Оформление")
        }
    }

    package var sections: [SettingsSection] {
        switch self {
        case .general: return [.general, .features, .hotKeys, .exclusions, .panel]
        case .capture: return [.screenshot, .shots, .qr]
        case .windowsInput: return [.switcher, .dock, .windows, .layout, .textInput, .smoothScroll, .cutPaste, .winKeys, .cheatSheet]
        case .files: return [.shelf, .downloads, .textEditor]
        case .system: return [.uninstaller, .cleanup, .monitor, .tasks]
        case .media: return [.volume, .videoPlayer, .music]
        case .calls: return [.meetings, .annotate, .share, .gaze]
        case .focus: return [.wellbeing, .focus]
        case .ai: return [.ai]
        case .remote: return [.pc, .remote]
        case .special: return [.hiddenScreen, .copilot, .homeLight]
        case .decor: return [.winter]
        }
    }
}

extension SettingsSection {
    package var group: SettingsGroup {
        SettingsGroup.allCases.first { $0.sections.contains(self) } ?? .general
    }

    /// Строка под заголовком в шапке страницы. Для «Общих» и «Снимков экрана» — из концепта, у остальных —
    /// первая фраза прежнего описания страницы (слова не менялись). Пусто — у страницы не было общего описания.
    /// Подписи, в которых есть значения из функций (сочетание панели, категории загрузок): подставляет приложение при запуске.
    package nonisolated(unsafe) static var dynamicSubtitle: (SettingsSection) -> String? = { _ in nil }

    package var subtitle: String {
        switch self {
        case .general: return L("Запуск, значки, обновления")
        case .features: return L("Включите только нужное. Выключенное пропадает из меню, поиска и сочетаний и не просит разрешений.")
        case .screenshot: return L("Куда сохранять и что делать после снимка")
        case .hotKeys: return L("Все сочетания Mac Utils.")
        case .exclusions: return L("В этих программах Mac Utils не перехватывает клавиши и колесо мыши: не работают переключатель окон ⌥Tab, подсказки при удержании ⌘, плавная прокрутка и исправление раскладки.")
        case .panel, .downloads: return Self.dynamicSubtitle(self) ?? ""
        case .textInput: return L("Автозамены macOS при наборе текста во всех программах.")
        case .focus: return L("Выбранная программа остаётся чёткой, а всё позади её окон размывается и чуть затемняется — ничего не отвлекает.")
        case .cutPaste: return L("⌘X — вырезать, ⌘V — переместить файлы и папки в Finder.")
        case .copilot: return L("Слушает звонок и подсказывает ответы в невидимой панели")
        case .hiddenScreen: return L("Claude и ChatGPT не видны в демонстрации экрана ни в одной программе")
        case .winKeys: return L("Ctrl+C, Ctrl+V и Ctrl+X работают как ⌘C, ⌘V и ⌘X.")
        case .dock: return L("Своя панель на каждом экране: в ней программы, у которых на этом экране есть окна.")
        case .smoothScroll: return L("Колесо обычной мыши прокручивает плавно, как трекпад.")
        case .windows: return L("Как в Windows: перетащите окно за заголовок к краю экрана — оно займёт половину, к углу — четверть, к верхнему краю — весь экран.")
        case .volume: return L("Своя громкость (0–150 %) и выключение звука для каждой программы.")
        case .layout: return L("Набрали по-русски в английской раскладке (ghbdtn) или наоборот (руддщ)? Нажмите горячую клавишу — текст переведётся (привет, hello).")
        case .shelf: return L("Временное место для файлов: положите их на полку, перейдите в нужную папку или программу и вытащите обратно — по одному или все сразу.")
        case .cheatSheet: return L("Удерживайте ⌘ — появятся все сочетания клавиш активной программы (из её меню) и Mac Utils.")
        case .qr: return L("Одно сочетание для двух дел: сделать QR-код из выделенного текста или прочитать QR-код с экрана.")
        case .annotate: return L("Стрелки, рамки, маркер и перо прямо поверх экрана — во время созвона, демонстрации или записи экрана (рисунки попадают в запись).")
        case .meetings: return L("Записывает звук созвона (собеседников и ваш микрофон отдельно), расшифровывает прямо на Mac (Whisper или распознавание Apple), а ИИ (ChatGPT или Claude) делает отчёт: итог, решения, задачи.")
        case .gaze: return L("В звонке глаза смотрят туда, куда вы выбрали, даже когда вы смотрите на экран.")
        case .ai: return L("ChatGPT (Codex) или Claude — через их программы на этом Mac, под вашим аккаунтом. Тексты, распознанный текст снимков, имена и начало файлов уходят в выбранный сервис.")
        case .textEditor: return L("Вкладки, кодировки и знаки $ для .frm и других текстов")
        case .videoPlayer: return L("Плейлист, субтитры, дорожки и запоминание места")
        case .remote: return L("AnyDesk и TeamViewer из своей таблицы: ⌃⌥⌘A, набрали имя — Enter")
        case .pc: return L("Связь с %@ на Windows-ПК напрямую через Tailscale", PCAppName.current)
        case .winter: return L("Снег и огни поверх рабочего стола. Клики проходят насквозь.")
        case .homeLight: return L("Есть ли свет, график отключений и история — в панели значка ПК")
        case .music, .share, .switcher, .wellbeing, .uninstaller, .monitor, .tasks, .cleanup, .shots: return ""
        }
    }
}
