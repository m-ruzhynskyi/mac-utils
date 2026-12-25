import Foundation

package enum HotKeyID {
    package static let settings: UInt32 = 1
    package static let screenshot: UInt32 = 2
    package static let screenshotOCR: UInt32 = 3
    package static let layoutFix: UInt32 = 4
    package static let tools: UInt32 = 5
    package static let dropShelf: UInt32 = 6
    package static let annotate: UInt32 = 8
    package static let fixText: UInt32 = 9
    package static let qr: UInt32 = 7
    /// 10…20 — раскладка окон (по одному на сочетание).
    package static let windowSnapBase: UInt32 = 10
    package static let appVolume: UInt32 = 30
    package static let windowPin: UInt32 = 31
    package static let meeting: UInt32 = 32
    package static let focus: UInt32 = 33
    package static let textEditor: UInt32 = 34
    package static let videoPlayer: UInt32 = 35
    package static let remoteConnections: UInt32 = 36
    package static let copilot: UInt32 = 40
    package static let copilotAnswer: UInt32 = 41
    package static let copilotScreen: UInt32 = 42
    package static let copilotPanel: UInt32 = 43
    package static let hiddenScreen: UInt32 = 37
    package static let hiddenScreenWindow: UInt32 = 38
    /// «Рабочий стол ПК» (MOON-6).
    package static let pcDesktop: UInt32 = 44
    /// ⌃⌥⌘O — открыть выделенную ссылку на ПК (MOON-5).
    package static let openOnPC: UInt32 = 45
    /// ⌃⌥⌘K — «Поиск функций» (палитра каталога «Функции»).
    package static let featureSearch: UInt32 = 46
    /// ⌃⌥⌘R — «Подключиться» к первому ПК по RDP (этап ③).
    package static let connectPC: UInt32 = 47
    /// ⌃⌥B — скрыть и вернуть плашку трансляции (только пока идёт эфир).
    package static let shareBar: UInt32 = 48
    /// ⌃⌥⌘U — пароль администратора в открытый сеанс AnyDesk/TeamViewer.
    package static let adminPassword: UInt32 = 49
    /// ⌃⌥⌘D — активное окно на панель Dock или обратно.
    package static let dockMiniWindow: UInt32 = 50
    /// ⌘E — новое окно Finder (как Win+E).
    package static let openFinder: UInt32 = 51
    /// Рамка на активном окне: за чем следить мини-окну (⌃⌥⌘S).
    package static let dockWatchArea: UInt32 = 52
    /// Убрать плитку слежения (⌃⌥⌘X).
    package static let dockRemoveArea: UInt32 = 53
}
