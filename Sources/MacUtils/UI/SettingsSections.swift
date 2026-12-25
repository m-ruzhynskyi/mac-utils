import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUL10n

// MARK: - Поиск по разделам

extension SettingsSection {
    /// О чём раздел — для поиска (кроме заголовка и названий сочетаний, которые добавляются сами).
    var keywords: String {
        switch self {
        case .features: return L("функции каталог включить выключить лишнее нужное скрыть показать возможности модули")
        case .general: return L("автозапуск вход в систему dock значок строка меню разрешения универсальный доступ запись экрана полный доступ к диску обновления версия что нового репозиторий")
        case .hotKeys: return L("сочетания клавиш горячие клавиши шорткаты переназначить конфликт занято hotkey shortcut команды ссылки url macutils:// siri spotlight автоматизация действия")
        case .exclusions: return L("исключения исключённые программы виртуальная машина parallels vmware utm виртуалбокс удалённый рабочий стол общий экран remote desktop teamviewer anydesk перехват клавиш колесо мыши не работает ⌥tab")
        case .panel: return L("панель вкладки порядок инструменты значок 🔧")
        case .music: return L("сейчас играет музыка spotify apple music плеер обложка")
        case .share: return L("трансляция экрана зрители id ретранслятор relay доверенные отпечаток ключ эфир")
        case .textInput: return L("ввод текста раскладка для приложения источник ввода язык")
        case .copilot: return L("подсказчик на встрече собеседование созвон вопросы ответы ии codex claude панель невидимая демонстрация экрана расшифровка микрофон")
        case .hiddenScreen: return L("скрытый экран claude chatgpt ии подсказка звонок демонстрация экрана zoom meet discord невидимый второй экран окно зеркало перед звонком наушники dock уведомления")
        case .focus: return L("фокус размытие фона затемнение")
        case .cutPaste: return L("вырезать вставить finder перенос файлов ⌘x ⌘v")
        case .winKeys: return L("клавиши windows ctrl c ctrl v ctrl x копировать вставить вырезать контрол")
        case .smoothScroll: return L("плавная прокрутка колесо мыши скорость инерция")
        case .switcher: return L("переключатель приложений ⌘tab окна превью")
        case .dock: return L("dock док панель программ на каждом экране монитор превью окон автоскрытие корзина закрепить")
        case .screenshot: return L("снимок скриншот разметка распознать текст ocr запись экрана видео gif длинный снимок шаги коллаж папка буфер")
        case .windows: return L("окна раскладка половины четверти прилипание поверх всех закрепить мониторы")
        case .volume: return L("громкость приложений звук микшер")
        case .layout: return L("раскладка ghbdtn исправить слово перевести клавиатуру")
        case .shelf: return L("полка файлы перетаскивание встряхнуть")
        case .cheatSheet: return L("шпаргалка удерживать ⌘ сочетания меню программы")
        case .downloads: return L("загрузки сортировка папки правила корзина")
        case .qr: return L("qr код ссылка распознать")
        case .annotate: return L("рисование на экране перо стрелка маркер презентация")
        case .wellbeing: return L("перерывы глаза тёплый экран ночной режим 20-20-20 не засыпать сон caffeinate кофеин")
        case .gaze: return L("взгляд в камеру глаза зрачки звонок zoom discord meet teams telegram obs syphon виртуальная камера смотреть в камеру")
        case .meetings: return L("записи встреч созвон микрофон расшифровка whisper отчёт")
        case .ai: return L("ии chatgpt codex claude openai anthropic исправить текст умные имена")
        case .uninstaller: return L("удаление программ остатки приложения")
        case .monitor: return L("монитор системы процессор память диск сеть батарея")
        case .tasks: return L("диспетчер задач процессы завершить")
        case .cleanup: return L("очистка диска кэш корзина загрузки место")
        case .shots: return L("мои снимки история поиск умная папка копии снимков")
        case .textEditor: return L("текстовый редактор блокнот notepad frm rtf txt log json xml csv кодировка вкладки знаки $ доллар открыть с помощью")
        case .videoPlayer: return L("видеоплеер видео плеер фильм сериал mp4 mov m4v mp3 субтитры srt ass дорожка скорость плейлист пропустить интро титры следующая серия кадр картинка в картинке pip")
        case .pc: return L("windows пк компьютер moonlight tailscale mu link связать сопряжение код mac utils share аптайм пинг клавиатура ctrl win ⌘c ⌘v копировать вставить строка меню значок точка sunshine свет пропал снова в сети подключить пресет адрес переименовать")
        case .winter: return L("зима снег снегопад сугробы гирлянда огни новый год праздник ёлка атмосфера метель декор")
        case .homeLight: return L("свет электричество отключения график yasno дтек дбж роутер лампа pi raspberry power-bot токен tailscale уведомления")
        case .remote: return L("удалённые подключения anydesk teamviewer удалённый доступ компьютеры id пароль таблица xlsx xls xml csv ods excel numbers ⌃⌥⌘a")
        }
    }

    /// Всё, по чему ищется раздел, — на всех трёх языках.
    var searchText: String {
        MUL10n.everyLanguage {
            let hotKeys = HotKeyAction.allCases.filter { $0.section == self }.map(\.title)
            return ([title, panelTitle, group.title, keywords] + hotKeys).joined(separator: " ")
        }
    }
}
