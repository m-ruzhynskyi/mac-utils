import os

/// Диагностика: `log stream --predicate 'subsystem == "com.mruzhynskyi.macutils"'`.
package enum Log {
    package static let scroll = Logger(subsystem: "com.mruzhynskyi.macutils", category: "scroll")
    package static let switcher = Logger(subsystem: "com.mruzhynskyi.macutils", category: "switcher")
    package static let capture = Logger(subsystem: "com.mruzhynskyi.macutils", category: "capture")
    package static let layout = Logger(subsystem: "com.mruzhynskyi.macutils", category: "layout")
    package static let window = Logger(subsystem: "com.mruzhynskyi.macutils", category: "window")
    package static let uninstall = Logger(subsystem: "com.mruzhynskyi.macutils", category: "uninstall")
    package static let ai = Logger(subsystem: "com.mruzhynskyi.macutils", category: "ai")
    package static let audio = Logger(subsystem: "com.mruzhynskyi.macutils", category: "audio")
    /// «Скрытый экран»: перенос окон, зеркало, передача курсора. Без содержимого окон и буфера.
    package static let hiddenScreen = Logger(subsystem: "com.mruzhynskyi.macutils", category: "hidden-screen")
    /// Видеоплеер: только коды и числа, без путей и имён файлов.
    package static let player = Logger(subsystem: "com.mruzhynskyi.macutils", category: "player")
    /// «Взгляд в камеру»: только числа и состояния, без кадров.
    package static let gaze = Logger(subsystem: "com.mruzhynskyi.macutils", category: "gaze")
    /// Windows-ПК через Moonlight (клавиши, статус ПК): только коды клавиш и состояния, без текста.
    package static let moonlight = Logger(subsystem: "com.mruzhynskyi.macutils", category: "moonlight")
    /// MU Link (канал Mac ↔ ПК): шаги, коды ошибок, отклик. Без ключей, кодов сопряжения и содержимого.
    package static let link = Logger(subsystem: "com.mruzhynskyi.macutils", category: "link")
    /// Перехваты клавиш и мыши: отключения по тайм-ауту и паузы. Только имя перехвата, без клавиш.
    package static let tap = Logger(subsystem: "com.mruzhynskyi.macutils", category: "tap")
    /// Горячие клавиши Mac Utils: номер (`HotKeyID`), какое сочетание стоит, снято ли, нажатия своих сочетаний. Других клавиш нет.
    package static let hotKey = Logger(subsystem: "com.mruzhynskyi.macutils", category: "hotkey")
    package static let pcStatus = Logger(subsystem: "com.mruzhynskyi.macutils", category: "pc-status")
}
