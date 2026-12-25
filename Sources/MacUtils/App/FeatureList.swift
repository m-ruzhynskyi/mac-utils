import Foundation
import MUCore
import MUDesign
import MUFeatureCatalog
import MUPower

/// Все функции каталога «Функции» (`.audit/features-catalog-1209/concept.md`). Модули функций о каталоге не знают:
/// выключатели — их же ключи настроек (`Pref.*Enabled`), свои ключи `feature.<id>` — только у тех, у кого выключателя не было.
/// Порядок — порядок карточек в каталоге внутри категории.
enum FeatureList {
    private typealias F = FeatureDescriptor

    private static func ids(_ actions: HotKeyAction...) -> [UInt32] { actions.map(\.hotKeyID) }
    private static func own(_ id: String) -> [String] { [FeatureDescriptor.ownKey(id)] }

    /// Умолчания прежних выключателей в версиях до каталога (`Pref.register` тех версий). ЗАМОРОЖЕНО: не менять вместе
    /// с `Pref.register` — по ним перенос записывает значения тем, кто обновился и эти ключи не трогал.
    static let legacyDefaults: [String: Bool] = [
        Pref.screenshot: true, Pref.screenshotLibrary: true, Pref.qr: true,
        Pref.switcher: true, Pref.windowSnap: true, Pref.windowPin: true, Pref.windowMemory: true, Pref.layoutFix: true,
        Pref.dock: false, Pref.smoothScroll: true, Pref.cutPaste: true, Pref.winKeys: false, Pref.cheatSheet: true,
        Pref.dropShelf: true, Pref.downloadsSort: false, Pref.appVolume: true,
        Pref.meetings: true, Pref.annotate: true, Pref.focus: true, Pref.ai: true, Pref.moonlightKeys: true,
    ]

    /// Наборы первого запуска (экран b концепта). Личного в них нет.
    static let presets: [FeaturePreset] = [
        FeaturePreset(id: "basic", title: LK("Основное"), featureIDs: ["screenshot", "windows", "layout", "uninstaller"], recommended: true),
        FeaturePreset(id: "fromWindows", title: LK("Перешёл с Windows"),
                      featureIDs: ["switcher", "winKeys", "cutPaste", "smoothScroll", "volume"]),
        FeaturePreset(id: "calls", title: LK("Звонки и встречи"), featureIDs: ["meetings", "annotate", "focus", "share"]),
        FeaturePreset(id: "files", title: LK("Файлы и система"),
                      featureIDs: ["shelf", "downloads", "textEditor", "videoPlayer", "cleanup", "monitor", "tasks"]),
    ]

    /// Что включено на чистой установке до выбора в окне первого запуска: рекомендуемые наборы.
    static var recommendedFeatures: Set<String> { Set(presets.filter(\.recommended).flatMap(\.featureIDs)) }

    static let all: [FeatureDescriptor] = [
        // Снимки и запись
        F(id: "screenshot", section: .screenshot, title: LK("Снимки экрана"),
          summary: LK("Снимок, запись экрана и GIF, распознать текст, длинный снимок, шаги."), symbol: "camera.viewfinder",
          category: .capture, keys: [Pref.screenshot], hotKeyIDs: ids(.screenshot, .screenshotOCR),
          permissions: [.screenRecording]),
        F(id: "shots", section: .shots, title: LK("Мои снимки"),
          summary: LK("История всех снимков с поиском по тексту на них."), symbol: "photo.on.rectangle.angled",
          category: .capture, keys: [Pref.screenshotLibrary], worksWith: ["screenshot"]),
        F(id: "qr", section: .qr, title: LK("Мгновенный QR"),
          summary: LK("Сделать QR-код из выделенного текста или прочитать QR-код с экрана."), symbol: "qrcode",
          category: .capture, keys: [Pref.qr], hotKeyIDs: ids(.qr), permissions: [.screenRecording, .accessibility]),

        // Окна и клавиатура
        F(id: "switcher", section: .switcher, title: LK("Переключатель ⌥Tab"),
          summary: LK("Переключение между окнами с превью, как в Windows."), symbol: "rectangle.on.rectangle",
          category: .windowsInput, keys: [Pref.switcher], permissions: [.accessibility]),
        F(id: "dock", section: .dock, title: "Dock",
          summary: LK("Своя панель на каждом экране: только программы с окнами на нём, превью окон и корзина."), symbol: "dock.rectangle",
          category: .windowsInput, keys: [Pref.dock], freshDefault: false,
          hotKeyIDs: ids(.dockMiniWindow, .dockWatchArea, .dockRemoveArea), permissions: [.accessibility]),
        F(id: "windows", section: .windows, title: LK("Окна"),
          summary: LK("К краю — половина экрана, к углу — четверть. Окно поверх всех, память расположения."),
          symbol: "rectangle.split.2x2", category: .windowsInput, keys: [Pref.windowSnap, Pref.windowPin, Pref.windowMemory],
          hotKeyIDs: ids(.windowPin), permissions: [.accessibility]),
        F(id: "layout", section: .layout, title: LK("Исправить раскладку"),
          summary: LK("Набрали «ghbdtn»? Одно сочетание — и будет «привет»."), symbol: "keyboard",
          category: .windowsInput, keys: [Pref.layoutFix], hotKeyIDs: ids(.layoutFix), permissions: [.accessibility]),
        F(id: "textInput", section: .textInput, title: LK("Ввод текста"),
          summary: LK("Своя раскладка для каждой программы и автозамены macOS."), symbol: "character.cursor.ibeam",
          category: .windowsInput, keys: own("textInput"), ownsKey: true, serviceKeys: [Pref.appInputSource]),
        F(id: "smoothScroll", section: .smoothScroll, title: LK("Плавная прокрутка"),
          summary: LK("Колесо обычной мыши прокручивает плавно, как трекпад."), symbol: "computermouse",
          category: .windowsInput, keys: [Pref.smoothScroll], permissions: [.accessibility]),
        F(id: "cutPaste", section: .cutPaste, title: LK("Вырезать и вставить в Finder"),
          summary: LK("⌘X, потом ⌘V — файлы и папки перемещаются."), symbol: "scissors",
          category: .windowsInput, keys: [Pref.cutPaste], permissions: [.accessibility, .automation]),
        F(id: "winKeys", section: .winKeys, title: LK("Клавиши Windows"),
          summary: LK("Ctrl+C, Ctrl+V и Ctrl+X работают как ⌘C, ⌘V и ⌘X."), symbol: "keyboard",
          category: .windowsInput, keys: [Pref.winKeys], permissions: [.accessibility]),
        F(id: "cheatSheet", section: .cheatSheet, title: LK("Шпаргалка ⌘"),
          summary: LK("Удерживайте ⌘ — появятся все сочетания активной программы."), symbol: "command",
          category: .windowsInput, keys: [Pref.cheatSheet], permissions: [.accessibility]),

        // Файлы
        F(id: "shelf", section: .shelf, title: LK("Полка"),
          summary: LK("Временное место для файлов при перетаскивании между папками и программами."), symbol: "tray.full",
          category: .files, keys: [Pref.dropShelf], hotKeyIDs: ids(.dropShelf)),
        F(id: "downloads", section: .downloads, title: LK("Сортировка загрузок"),
          summary: LK("Раскладывает «Загрузки» по папкам по вашим правилам."), symbol: "arrow.down.circle",
          category: .files, keys: [Pref.downloadsSort], permissions: [.automation]),
        F(id: "textEditor", section: .textEditor, title: LK("Текстовый редактор"),
          summary: LK("Вкладки, кодировки и знаки $ для .frm и других текстов."), symbol: "doc.plaintext",
          category: .files, keys: own("textEditor"), ownsKey: true, hotKeyIDs: ids(.textEditor)),

        // Система
        F(id: "uninstaller", section: .uninstaller, title: LK("Удаление программ"),
          summary: LK("Удаляет программу вместе с её остатками."), symbol: "trash",
          category: .system, keys: own("uninstaller"), ownsKey: true, permissions: [.fullDiskAccess]),
        F(id: "cleanup", section: .cleanup, title: LK("Очистка диска"),
          summary: LK("Кэши, корзина, старые загрузки — что занимает место."), symbol: "externaldrive.badge.minus",
          category: .system, keys: own("cleanup"), ownsKey: true),
        F(id: "monitor", section: .monitor, title: LK("Монитор системы"),
          summary: LK("Процессор, память, диск, сеть и батарея."), symbol: "gauge.with.dots.needle.67percent",
          category: .system, keys: own("monitor"), ownsKey: true),
        F(id: "tasks", section: .tasks, title: LK("Диспетчер задач"),
          summary: LK("Процессы: кто нагружает Mac, завершить зависшее."), symbol: "list.bullet.rectangle",
          category: .system, keys: own("tasks"), ownsKey: true),

        // Звук и медиа
        F(id: "volume", section: .volume, title: LK("Громкость программ"),
          summary: LK("Своя громкость и выключение звука для каждой программы."), symbol: "speaker.wave.2",
          category: .media, keys: [Pref.appVolume], hotKeyIDs: ids(.appVolume), permissions: [.accessibility]),
        F(id: "videoPlayer", section: .videoPlayer, title: LK("Видеоплеер"),
          summary: LK("Плейлист, субтитры, дорожки и запоминание места."), symbol: "play.rectangle",
          category: .media, keys: own("videoPlayer"), ownsKey: true, hotKeyIDs: ids(.videoPlayer)),
        F(id: "music", section: .music, title: LK("Музыка"),
          summary: LK("Что сейчас играет в Spotify или Музыке — во вкладке панели."), symbol: "music.note",
          category: .media, keys: own("music"), ownsKey: true, permissions: [.automation]),

        // Звонки и показ
        F(id: "meetings", section: .meetings, title: LK("Записи встреч"),
          summary: LK("Звук созвона, расшифровка на Mac, отчёт ИИ."), symbol: "waveform.badge.mic",
          category: .calls, keys: [Pref.meetings], hotKeyIDs: ids(.meeting),
          permissions: [.microphone, .screenRecording], worksWith: ["ai"]),
        F(id: "annotate", section: .annotate, title: LK("Рисование на экране"),
          summary: LK("Стрелки, рамки, маркер и перо поверх экрана во время показа."), symbol: "pencil.tip.crop.circle",
          category: .calls, keys: [Pref.annotate], hotKeyIDs: ids(.annotate), permissions: [.screenRecording]),
        F(id: "share", section: .share, title: LK("Трансляция экрана"),
          summary: LK("Показать свой экран по коду, без сторонних программ."), symbol: "dot.radiowaves.left.and.right",
          category: .calls, keys: own("share"), ownsKey: true, hotKeyIDs: ids(.shareBar), permissions: [.screenRecording]),
        F(id: "gaze", section: .gaze, title: LK("Взгляд в камеру"),
          summary: LK("В звонке взгляд направлен в камеру, даже когда вы смотрите на экран."), symbol: "eye",
          category: .calls, keys: own("gaze"), ownsKey: true, freshDefault: false, permissions: [.camera]),

        // Сосредоточение
        F(id: "wellbeing", section: .wellbeing, title: LK("Перерывы и тёплый экран"),
          summary: LK("Напоминания о перерывах, тёплый экран вечером, «Не засыпать»."), symbol: "sun.horizon",
          category: .focus, keys: own("wellbeing"), ownsKey: true, serviceKeys: [Pref.breakReminder, Pref.warmScreen]),
        F(id: "focus", section: .focus, title: LK("Фокус"),
          summary: LK("Выбранная программа остаётся чёткой, всё позади размывается."), symbol: "scope",
          category: .focus, keys: [Pref.focus], hotKeyIDs: ids(.focus)),

        // ИИ
        F(id: "ai", section: .ai, title: LK("ИИ"),
          summary: LK("Исправить текст, умные имена, отчёты — через ChatGPT (Codex) или Claude на этом Mac."), symbol: "sparkles",
          category: .ai, keys: [Pref.ai], hotKeyIDs: ids(.fixText), permissions: [.accessibility]),

        // Удалённый доступ
        F(id: "pc", section: .pc, title: LK("Windows-ПК"),
          // Имя приложения на ПК — PCAppName.fallback («MU Station»): описание хранит ключ, переводится при показе.
          summary: LK("Связь с MU Station на ПК через Tailscale: статус, Moonlight, буфер, файлы, ссылки."), symbol: "pc",
          category: .remote, keys: own("pc"), ownsKey: true, freshDefault: false, hotKeyIDs: ids(.pcDesktop, .openOnPC, .connectPC),
          personal: true, keywords: LK("пк компьютер moonlight sunshine tailscale mu link rdp windows app")),
        F(id: "moonlightKeys", section: nil, title: LK("Клавиатура Mac в Moonlight"),
          summary: LK("⌘C, ⌘V и ⌘Tab в Moonlight работают на ПК как Ctrl и Alt."), symbol: "keyboard.badge.ellipsis",
          category: .remote, keys: [Pref.moonlightKeys], freshDefault: false, permissions: [.accessibility],
          worksWith: ["pc"], requires: ["pc"], personal: true, keywords: "moonlight"),
        F(id: "remote", section: .remote, title: LK("Удалённые подключения"),
          summary: LK("AnyDesk и TeamViewer из своей таблицы: набрали имя — Enter."), symbol: "display.2",
          category: .remote, keys: own("remote"), ownsKey: true, freshDefault: false, hotKeyIDs: ids(.remoteConnections, .adminPassword),
          permissions: [.accessibility], personal: true, keywords: LK("anydesk teamviewer удалённый доступ")),

        // Особое
        F(id: "hiddenScreen", section: .hiddenScreen, title: LK("Скрытый экран"),
          summary: LK("Claude и ChatGPT не видны в демонстрации экрана."), symbol: "eye.slash",
          category: .special, keys: own("hiddenScreen"), ownsKey: true, freshDefault: false,
          hotKeyIDs: ids(.hiddenScreen, .hiddenScreenWindow), permissions: [.accessibility, .screenRecording], personal: true,
          keywords: LK("claude chatgpt невидимый демонстрация")),
        F(id: "copilot", section: .copilot, title: LK("Подсказчик на встрече"),
          summary: LK("Слушает звонок и подсказывает ответы в невидимой панели."), symbol: "text.bubble",
          category: .special, keys: own("copilot"), ownsKey: true, freshDefault: false,
          hotKeyIDs: ids(.copilot, .copilotAnswer, .copilotScreen, .copilotPanel),
          permissions: [.microphone, .screenRecording], worksWith: ["ai", "hiddenScreen"], personal: true,
          keywords: LK("собеседование подсказки")),
        F(id: "homeLight", section: .homeLight, title: LK("Свет дома"),
          summary: LK("Есть ли свет, график отключений и история — в панели значка ПК."), symbol: "lightbulb",
          category: .special, keys: own("homeLight"), ownsKey: true, freshDefault: false, serviceKeys: [PowerPrefs.enabled],
          worksWith: ["pc"], personal: true, keywords: LK("электричество отключения график yasno дтек")),

        // Оформление
        F(id: "winter", section: .winter, title: LK("Зима"),
          summary: LK("Снег и огни поверх рабочего стола. Клики проходят насквозь."), symbol: "snowflake",
          category: .decor, keys: own("winter"), ownsKey: true, freshDefault: false),
    ]
}
