import Foundation
import MUCore

package enum SettingsSection: String, CaseIterable, Identifiable {
    case general, hotKeys, exclusions, panel, music, share, hiddenScreen, copilot, focus, textInput, cutPaste, winKeys, smoothScroll, switcher, dock, screenshot, windows, volume, layout, shelf, cheatSheet, downloads, qr,
         annotate, wellbeing, meetings, gaze, ai,
         uninstaller, monitor, tasks, cleanup, shots, textEditor, videoPlayer, remote, pc, homeLight, winter,
         features

    package var id: String { rawValue }

    /// Короткое имя для вкладки панели 🔧.
    package var panelTitle: String {
        switch self {
        case .uninstaller: return L("Программы")
        case .monitor: return L("Монитор")
        case .tasks: return L("Задачи")
        case .cleanup: return L("Очистка")
        case .shots: return L("Снимки")
        case .textEditor: return L("Редактор")
        case .videoPlayer: return L("Плеер")
        case .remote: return L("Удалённые")
        case .pc: return L("ПК")
        case .homeLight: return L("Свет")
        case .winter: return L("Зима")
        case .cutPaste: return L("Вырезать")
        case .winKeys: return "Ctrl"
        case .copilot: return L("Подсказчик")
        case .hiddenScreen: return L("Скрытый")
        case .smoothScroll: return L("Прокрутка")
        case .switcher: return L("Переключатель")
        case .dock: return "Dock"
        case .screenshot: return L("Скриншоты")
        case .windows: return L("Окна")
        case .volume: return L("Громкость")
        case .layout: return L("Раскладка")
        case .shelf: return L("Полка")
        case .cheatSheet: return L("Шпаргалка")
        case .downloads: return L("Загрузки")
        case .qr: return "QR"
        case .annotate: return L("Рисование")
        case .wellbeing: return L("Перерывы")
        case .meetings: return L("Встречи")
        case .gaze: return L("Взгляд")
        case .ai: return L("ИИ")
        case .general: return L("Общие")
        case .features: return L("Функции")
        case .hotKeys: return L("Клавиши")
        case .exclusions: return L("Исключения")
        case .panel: return L("Панель")
        case .music: return L("Музыка")
        case .share: return L("Трансляция")
        case .textInput: return L("Ввод")
        case .focus: return L("Фокус")
        }
    }

    package var title: String {
        switch self {
        case .general: return L("Общие")
        case .features: return L("Функции")
        case .hotKeys: return L("Горячие клавиши")
        case .exclusions: return L("Исключённые программы")
        case .panel: return L("Панель в строке меню")
        case .music: return L("Музыка")
        case .share: return L("Трансляция экрана")
        case .textInput: return L("Ввод текста")
        case .focus: return L("Фокус")
        case .cutPaste: return L("Вырезать и вставить")
        case .winKeys: return L("Клавиши Windows")
        case .copilot: return L("Подсказчик на встрече")
        case .hiddenScreen: return L("Скрытый экран")
        case .smoothScroll: return L("Плавная прокрутка")
        case .switcher: return L("Переключатель приложений")
        case .dock: return "Dock"
        case .screenshot: return L("Снимки экрана")
        case .windows: return L("Окна")
        case .volume: return L("Громкость")
        case .layout: return L("Раскладка")
        case .shelf: return L("Полка")
        case .cheatSheet: return L("Шпаргалка")
        case .downloads: return L("Загрузки")
        case .qr: return L("QR-коды")
        case .annotate: return L("Рисование на экране")
        case .wellbeing: return L("Перерывы и тёплый экран")
        case .meetings: return L("Записи встреч")
        case .gaze: return L("Взгляд в камеру")
        case .ai: return L("ИИ")
        case .uninstaller: return L("Удаление программ")
        case .monitor: return L("Монитор системы")
        case .tasks: return L("Диспетчер задач")
        case .cleanup: return L("Очистка диска")
        case .shots: return L("Мои снимки")
        case .textEditor: return L("Текстовый редактор")
        case .videoPlayer: return L("Видеоплеер")
        case .remote: return L("Удалённые подключения")
        case .pc: return L("Windows-ПК")
        case .homeLight: return L("Свет дома")
        case .winter: return L("Зима")
        }
    }

    package var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .features: return "square.grid.2x2"
        case .hotKeys: return "keyboard.badge.ellipsis"
        case .exclusions: return "rectangle.on.rectangle.slash"
        case .panel: return "menubar.rectangle"
        case .music: return "music.note"
        case .share: return "dot.radiowaves.left.and.right"
        case .textInput: return "character.cursor.ibeam"
        case .focus: return "scope"
        case .cutPaste: return "scissors"
        case .winKeys: return "keyboard"
        case .copilot: return "text.bubble"
        case .hiddenScreen: return "eye.slash"
        case .smoothScroll: return "computermouse"
        case .switcher: return "rectangle.on.rectangle"
        case .dock: return "dock.rectangle"
        case .screenshot: return "camera.viewfinder"
        case .windows: return "rectangle.split.2x2"
        case .volume: return "speaker.wave.2"
        case .layout: return "keyboard"
        case .shelf: return "tray.full"
        case .cheatSheet: return "command"
        case .downloads: return "arrow.down.circle"
        case .qr: return "qrcode"
        case .annotate: return "pencil.tip.crop.circle"
        case .wellbeing: return "sun.horizon"
        case .meetings: return "waveform.badge.mic"
        case .gaze: return "eye"
        case .ai: return "sparkles"
        case .uninstaller: return "trash"
        case .monitor: return "gauge.with.dots.needle.67percent"
        case .tasks: return "list.bullet.rectangle"
        case .cleanup: return "externaldrive.badge.minus"
        case .shots: return "photo.on.rectangle.angled"
        case .textEditor: return "doc.plaintext"
        case .videoPlayer: return "play.rectangle"
        case .remote: return "display.2"
        case .pc: return "pc"
        case .homeLight: return "lightbulb"
        case .winter: return "snowflake"
        }
    }
}
