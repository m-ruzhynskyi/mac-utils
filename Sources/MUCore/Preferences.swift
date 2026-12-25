import Foundation

/// Ключи UserDefaults. Значения по умолчанию регистрируются при запуске.
package enum Pref {
    package static let didShowWelcome = "didShowWelcome"
    /// Тема интерфейса: «system» (по умолчанию) | «light» | «dark». Только наш домен, настройки macOS не трогаем.
    package static let themeMode = "appThemeMode"
    /// Первый запуск: `false` — вводные шаги ещё не пройдены (ставится только на чистой установке), `true` — пройдены.
    /// Нет значения — вводных шагов не было (обновление с прежней версии): настройки открываются сразу.
    package static let onboardingDone = "onboardingDone"

    package static let cutPaste = "cutPasteEnabled"
    package static let cutPanel = "cutPanelEnabled"
    /// Ctrl+C / Ctrl+V / Ctrl+X как ⌘C / ⌘V / ⌘X во всех программах (по умолчанию выключено).
    package static let winKeys = "winKeysEnabled"
    /// Свой список программ, где Ctrl остаётся как есть (bundle id; запись с точкой на конце — префикс). Только для «Клавиш Windows».
    package static let winKeysExcluded = "winKeysExcludedApps"
    /// Выключенные сочетания «Клавиш Windows» (массив `WinKeysShortcut.id`, например `["a", "f"]`). Нет значения — включены все.
    package static let winKeysDisabled = "winKeysDisabledShortcuts"
    /// «Скрытый экран»: bundle id программ, окна которых живут на скрытом дисплее. Нет значения — Claude и ChatGPT.
    package static let hiddenScreenApps = "hiddenScreenApps"
    /// Клавиатура Mac в Moonlight (MOON-2): включено; свои вкл/выкл замен (id → Bool); ⌘Q в окне стрима («none» | «altF4»).
    package static let moonlightKeys = "moonlightKeysEnabled"
    package static let moonlightKeysOverrides = "moonlightKeysOverrides"
    package static let moonlightKeysQuit = "moonlightKeysQuit"
    /// Клавиатура Mac в Windows App (этап ④): небольшой режим поверх родных настроек Windows App, по умолчанию выключен.
    package static let windowsAppKeys = "windowsAppKeysEnabled"
    /// «Подключаться без окна Windows App» (winapp-hidden-1212): только окно сеанса, по умолчанию выключено.
    package static let windowsAppHidden = "windowsAppHiddenConnect"
    /// «Разбудить» (Wake-on-LAN) в строке ПК панели значка: по умолчанию не показывается (решение 21.12).
    package static let pcShowWake = "pcShowWake"
    /// Вкладка панели значка ПК («ПК» | «Свет»): последняя выбранная — состояние, не настройка.
    package static let pcPanelTab = "pcPanelTab"
    /// ДБЖ ПК (MOON-7): окно «Пропал свет» на Mac при пропаже света у ПК.
    package static let pcPowerPanel = "pcPowerPanel"
    /// Последние данные ДБЖ ПК — состояние, не настройка.
    package static let pcPowerLast = "pcPowerLast"
    /// Общий буфер Mac ↔ ПК (MOON-1): включён; «всегда» (иначе — пока открыт стрим); не передавать пароли.
    package static let pcClipboard = "pcClipboard"
    package static let pcClipboardAlways = "pcClipboardAlways"
    package static let pcClipboardKeepPasswords = "pcClipboardKeepPasswords"
    /// Ссылки Mac → ПК (MOON-5): «Открыть на ПК», ⌥⌘O. Работает только со связанным ПК.
    package static let pcLinks = "pcLinks"
    /// Внутренние, без интерфейса — до результата проверки пользователя: уровень перехвата («session» | «hid»), путь своих
    /// событий и Win+L («pid» | «hid» | «session»), горячие клавиши Mac Utils в Moonlight («pass» | «capture»).
    package static let moonlightKeysTap = "moonlightKeysTapLevel"
    package static let moonlightKeysPost = "moonlightKeysPostRoute"
    package static let moonlightKeysShot = "moonlightKeysShot"
    /// Ctrl замены: «flags» — флагом в событии, «press» — настоящим нажатием (по результату прототипа).
    package static let moonlightKeysCtrl = "moonlightKeysCtrl"
    /// ⌘ при замене: «hide» — придерживать, пока не ясно, будет ли замена; «pass» — как есть (запасной вариант).
    package static let moonlightKeysCmd = "moonlightKeysCmd"

    package static let smoothScroll = "smoothScrollEnabled"
    package static let smoothSpeed = "smoothScrollSpeed"
    package static let smoothDuration = "smoothScrollDuration"

    /// Свой Dock (MUDock): главный выключатель, по умолчанию выключен.
    package static let dock = "dockEnabled"

    package static let switcher = "appSwitcherEnabled"
    /// "option" — ⌥Tab, "command" — заменить системный ⌘Tab.
    package static let switcherModifier = "appSwitcherModifier"
    package static let switcherPreviews = "appSwitcherPreviews"

    package static let screenshot = "screenshotEnabled"
    package static let screenshotFolder = "screenshotFolder"
    /// Куда отправлять снимок по Enter / двойному клику: "clipboard", "folder", "both".
    package static let screenshotDestination = "screenshotDestination"
    /// Раскладка коллажа шагов: "auto" (по умолчанию), "vertical", "horizontal", "grid".
    package static let screenshotStepsLayout = "screenshotStepsLayout"
    package static let screenshotStepsEqualSize = "screenshotStepsEqualSize"
    package static let screenshotStepsFrame = "screenshotStepsFrame"
    package static let screenshotStepsTitles = "screenshotStepsTitles"
    package static let screenshotStepsBadges = "screenshotStepsBadges"
    package static let screenshotStepsArrows = "screenshotStepsArrows"
    /// Рамка окна macOS для обычных снимков включена по умолчанию (кнопка / F в оверлее).
    package static let screenshotFrameDefault = "screenshotFrameDefault"
    /// Фон под рамкой и коллажем: см. ShotBackground.
    package static let screenshotBackground = "screenshotBackground"
    /// Наводишь на окно — оно выделяется и снимается кликом; выключено — область только вручную.
    package static let screenshotWindowSnap = "screenshotWindowSnap"

    /// Запись экрана: "mp4" или "gif", кадров в секунду (MP4), курсор, звук системы, микрофон.
    package static let recordingFormat = "recordingFormat"
    package static let recordingFPS = "recordingFPS"
    package static let recordingCursor = "recordingCursor"
    package static let recordingAudio = "recordingAudio"
    package static let recordingMicrophone = "recordingMicrophone"
    /// Папка для видео; пусто — как у снимков.
    package static let recordingFolder = "recordingFolder"
    package static let recordingCopy = "recordingCopy"

    /// ⌘E — открыть Finder (переключатель на странице «Горячие клавиши»).
    package static let finderHotKey = "finderHotKeyEnabled"
    package static let windowSnap = "windowSnapEnabled"
    package static let windowSnapDrag = "windowSnapDrag"
    /// Отступ между окнами: 0, 4 или 8 pt.
    package static let windowSnapGap = "windowSnapGap"
    /// "controlOption" (⌃⌥, по умолчанию), "controlCommand", "optionCommand".
    package static let windowSnapModifier = "windowSnapModifier"

    package static let appVolume = "appVolumeEnabled"
    /// JSON: bundle id → громкость и выключение (только не 100 %).
    package static let appVolumes = "appVolumes"
    package static let appVolumeKeyCode = "appVolumeKeyCode"
    package static let appVolumeModifiers = "appVolumeModifiers"

    /// Последняя открытая вкладка окна «Инструменты».
    package static let toolsTab = "toolsTab"
    /// Скрытые вкладки панели 🔧 (через запятую) — прежняя настройка.
    package static let toolsHiddenTabs = "toolsHiddenTabs"
    /// Вкладки панели 🔧: разделы настроек через запятую, в порядке настроек.
    package static let toolsPanelTabs = "toolsPanelTabs"
    /// Вкладка «Музыка» уже добавлена в панель 🔧 (один раз при обновлении).
    package static let panelTabsMusicAdded = "panelTabsMusicAdded"
    /// Согласие на значок «Инструменты» в Программах: нет ключа — ещё не спрашивали.
    package static let toolsLauncherInstall = "toolsLauncherInstall"
    /// «Полка» для файлов (встряхнуть мышь при перетаскивании или ⌃⌥D).
    package static let dropShelf = "dropShelfEnabled"
    /// «Шпаргалка»: удержание ⌘ показывает сочетания клавиш; задержка в секундах.
    package static let cheatSheet = "cheatSheetEnabled"
    package static let cheatSheetDelay = "cheatSheetDelay"
    /// Автосортировка «Загрузок» (по умолчанию выключена) и срок до Корзины в днях (0 — никогда).
    package static let downloadsSort = "downloadsSortEnabled"
    package static let downloadsTrashDays = "downloadsTrashDays"
    /// Свои правила «Загрузок»: расширение (без точки) → папка.
    package static let downloadsCustomRules = "downloadsCustomRules"
    /// Умная папка снимков (по дням и программам, поиск по тексту) и сбор системных снимков ⌘⇧3/4.
    package static let screenshotLibrary = "screenshotLibraryEnabled"
    package static let screenshotLibrarySystem = "screenshotLibrarySystem"
    package static let screenshotLibraryImported = "screenshotLibraryImported"
    /// Сохранять в умную папку и то, что скопировано только в буфер.
    package static let screenshotLibraryClipboard = "screenshotLibraryClipboard"
    /// Через сколько дней снимки и видео уходят в Корзину (0 — никогда).
    package static let screenshotLibraryTrashDays = "screenshotLibraryTrashDays"
    /// Мгновенный QR (⌃⌥Q).
    package static let qr = "qrEnabled"
    /// Раскладка по программам: включено, запоминать последнюю, правила и запомненное (bundle id → id раскладки).
    package static let appInputSource = "appInputSourceEnabled"
    package static let appInputRemember = "appInputSourceRemember"
    package static let appInputRules = "appInputSourceRules"
    package static let appInputRemembered = "appInputSourceRemembered"
    /// Значок Mac Utils в строке меню (клик — «Инструменты»).
    package static let menuBarIcon = "menuBarIconEnabled"
    /// Показывать Mac Utils в Dock (по умолчанию нет — работает в фоне).
    package static let showInDock = "showInDock"
    /// Режим «Фокус»: размытие всего позади программы (⌃⌥F).
    package static let focus = "focusEnabled"
    package static let focusFollow = "focusFollow"
    package static let focusStrength = "focusStrength"
    /// Музыка: что играло последним и плеер по умолчанию (bundle id или https://…).
    package static let musicLast = "musicLast"
    package static let musicPlayer = "musicPlayer"
    /// Адрес ретранслятора трансляции экрана (relay/, Cloudflare Workers).
    package static let shareServer = "shareServer"
    package static let shareAudio = "shareAudio"
    /// Имя ведущего/зрителя для трансляции (по умолчанию общее «Mac», без имени владельца компьютера).
    package static let shareName = "shareName"
    /// Зрители могут ставить метки и рисовать поверх экрана ведущего.
    package static let shareAllowMarks = "shareAllowMarks"
    /// Перед первым скрытием плашки трансляции уже показано, как её вернуть.
    package static let shareBarHideExplained = "shareBarHideExplained"
    /// Куда ведущий перетащил плашку трансляции (JSON `ShareBarPlace`); нет — сверху по центру.
    package static let shareBarPlace = "shareBarPlace"
    /// Зрители сами переключают, какой монитор ведущего транслируется (без вопроса; ведущему — уведомление).
    /// По умолчанию выключено (приватность): ведущий включает один раз в настройках трансляции.
    package static let shareAllowMonitorSwitch = "shareAllowMonitorSwitch"
    /// Свой постоянный 10-значный ID и история подключений (JSON).
    package static let shareID = "shareID"
    package static let shareHistory = "shareHistory"
    /// Программы, чей звук не идёт в трансляцию (bundle id).
    package static let shareMutedApps = "shareMutedApps"
    /// Прежнее «Не передавать звонки» (`shareMuteCalls`) больше ничего не делает и не читается: звонки идут зрителям,
    /// исключаются только программы из `shareMutedApps`. Сохранённое значение не трогаем.
    /// Шпаргалка остаётся открытой после удержания ⌘ и закрывается повторным нажатием ⌘.
    package static let cheatSheetSticky = "cheatSheetSticky"

    /// Напоминание о перерыве: каждые N минут, длительность перерыва в секундах.
    package static let breakReminder = "breakReminderEnabled"
    package static let breakInterval = "breakIntervalMinutes"
    package static let breakDuration = "breakDurationSeconds"
    /// Тёплый экран вечером: сила (0…1) для встроенного и внешних мониторов, часы начала и конца.
    package static let warmScreen = "warmScreenEnabled"
    package static let warmStrength = "warmScreenStrength"
    package static let warmExternalStrength = "warmScreenExternalStrength"
    package static let warmFrom = "warmScreenFromHour"
    package static let warmTo = "warmScreenToHour"
    /// «Поверх всех» (⌃⌥P) и прозрачность копии; запоминание окон по мониторам.
    package static let windowPin = "windowPinEnabled"
    package static let windowPinOpacity = "windowPinOpacity"
    package static let windowMemory = "windowMemoryEnabled"
    /// Рисование поверх экрана (⌃⌥A).
    package static let annotate = "annotateEnabled"

    /// ИИ через ChatGPT (Codex) или Claude: общий выключатель, сервис ("codex" / "claude"), запасной и отдельные функции.
    package static let ai = "aiEnabled"
    package static let aiProvider = "aiProvider"
    /// Если выбранный сервис не ответил за `aiFallbackSeconds` секунд (или ошибся) — спросить второй.
    package static let aiFallback = "aiFallback"
    package static let aiFallbackSeconds = "aiFallbackSeconds"
    package static let aiFixText = "aiFixText"
    package static let aiShotNames = "aiShotNames"
    package static let aiShotSearch = "aiShotSearch"
    package static let aiDownloads = "aiDownloadsSuggest"
    package static let aiDownloadsTags = "aiDownloadsTags"
    package static let aiTasks = "aiTasks"
    package static let aiCleanup = "aiCleanup"
    package static let aiShelf = "aiShelf"
    /// Записи встреч (⌃⌥M): микрофон, язык расшифровки, отчёт ИИ.
    package static let meetings = "meetingsEnabled"
    package static let meetingsMicrophone = "meetingsMicrophone"
    package static let meetingsLanguage = "meetingsLanguage"
    package static let meetingsReport = "meetingsReport"
    /// Движок расшифровки: "whisper" (если установлен) или "apple".
    package static let meetingsEngine = "meetingsEngine"

    package static let layoutFix = "layoutFixEnabled"
    /// Горячая клавиша: код клавиши и модификаторы Carbon (по умолчанию ⌘P).
    package static let layoutFixKeyCode = "layoutFixKeyCode"
    package static let layoutFixModifiers = "layoutFixModifiers"
    /// Переключать раскладку системы после исправления.
    package static let layoutFixSwitchSource = "layoutFixSwitchSource"

    package static let autoUpdate = "autoUpdateEnabled"
    package static let updateRepo = "updateRepository"
    package static let justUpdatedTo = "justUpdatedTo"
    /// Линейка версий (например, «1.3»), для которой уже показали «Что нового».
    package static let lastSeenChangelog = "lastSeenChangelog"
    /// Тёплый экран: "schedule" — по времени, "manual" — включается вручную.
    package static let warmMode = "warmScreenMode"
    package static let warmManualOn = "warmScreenManualOn"
    /// «Не засыпать»: последний выбранный срок (сама функция после запуска всегда выключена).
    package static let keepAwakeDuration = "keepAwakeDuration"

    /// Текстовый редактор: «Пропускать первые N» знаков `$` (одна настройка на все файлы), новые документы,
    /// восстановление вкладок, черновики, вид и недавние файлы (пути, последний — первым).
    package static let editorSkipFirst = "editorSkipFirst"
    package static let editorSkipCount = "editorSkipCount"
    package static let editorNewEncoding = "editorNewEncoding"
    package static let editorNewLineEnding = "editorNewLineEnding"
    package static let editorRestoreSession = "editorRestoreSession"
    package static let editorAutosaveDrafts = "editorAutosaveDrafts"
    package static let editorWrap = "editorWrap"
    package static let editorZoom = "editorZoom"
    package static let editorDollarPanel = "editorDollarPanel"
    /// Вид: невидимые символы и подсветка парных скобок.
    package static let editorInvisibles = "editorInvisibles"
    package static let editorBrackets = "editorBrackets"
    /// «Документ»: автозамена «--» → «—» и кавычек в «ёлочки» (по умолчанию выключена).
    package static let docAutocorrect = "docAutocorrect"
    /// «Документ»: проверка орфографии (по умолчанию выключена — подчёркивание попадает в офскрин-снимки для сверки с Word).
    package static let docSpelling = "docSpelling"
    /// Ширина табуляции в пробелах (табы ↔ пробелы, отступ таба на экране).
    package static let editorTabWidth = "editorTabWidth"
    /// Поиск в папке: последняя папка и маска имён.
    package static let editorFolderSearchPath = "editorFolderSearchPath"
    package static let editorFolderSearchMask = "editorFolderSearchMask"
    package static let editorRecent = "editorRecent"
    /// Режим «Код» / «Документ» по расширению (последний выбор).
    package static let editorViewModes = "editorViewModes"
    /// Выбранная вкладка ленты «Документа» (только её ключ: home, insert, layout, view).
    package static let editorRibbonTab = "editorRibbonTab"
    /// Вкладка «Редактор» уже добавлена в панель 🔧 (один раз при обновлении).
    package static let panelTabsEditorAdded = "panelTabsEditorAdded"

    /// Видеоплеер: просмотр, субтитры, пропуск, «Мои снимки», последние выбранные языки и недавние файлы.
    package static let playerRememberPosition = "playerRememberPosition"
    package static let playerSeekStep = "playerSeekStep"
    package static let playerKeepAwake = "playerKeepAwake"
    package static let playerKeepPitch = "playerKeepPitch"
    package static let playerVolume = "playerVolume"
    package static let playerSubtitlesNearby = "playerSubtitlesNearby"
    package static let playerSubtitleSize = "playerSubtitleSize"
    package static let playerSubtitleBackground = "playerSubtitleBackground"
    package static let playerSubtitleLanguage = "playerSubtitleLanguage"
    package static let playerAudioLanguage = "playerAudioLanguage"
    package static let playerSkipAuto = "playerSkipAuto"
    package static let playerNextEpisode = "playerNextEpisode"
    /// Папки, где кнопку «Пропустить…» просили не показывать.
    package static let playerSkipHiddenFolders = "playerSkipHiddenFolders"
    /// Двойной клик по видео в «Моих снимках»: true — плеер Mac Utils, false — программа по умолчанию.
    package static let playerOpensShots = "playerOpensShots"
    package static let playerRecent = "playerRecent"
    package static let playerFinished = "playerFinished"

    /// Ключи прежнего ИИ на локальной модели (адрес сервера и имя модели): у ChatGPT (Codex) и Claude им нет пары.
    package static let removedAIKeys = ["aiURL", "aiModel"]

    /// Ключи, которые больше не нужны: прочитать (в журнал — только сам факт) и забыть. Повторный вызов ничего не меняет.
    /// Возвращает забытые ключи.
    @discardableResult
    package static func forgetRemovedKeys(in defaults: UserDefaults = .standard) -> [String] {
        let present = removedAIKeys.filter { defaults.object(forKey: $0) != nil }
        for key in present { defaults.removeObject(forKey: key) }
        if !present.isEmpty { Log.ai.info("Настройки прежнего ИИ забыты: \(present.joined(separator: ", "), privacy: .public)") }
        return present
    }

    /// Фоновые ИИ-функции: сами, без действия человека, отправляют содержимое в ChatGPT (Codex) или Claude —
    /// текст каждого снимка экрана, начало каждого скачанного файла, файлы на полке, расшифровку каждой встречи.
    /// По умолчанию выключены: включаются только явно, на странице «ИИ» (отчёты — и на странице «Встречи»).
    /// Ручные (исправление текста, панель, кнопка «Сделать отчёт» у встречи) — включены.
    package static let aiBackgroundKeys = [aiShotNames, aiDownloadsTags, aiShelf, meetingsReport]
    /// Отметка: переход с локальной модели на облачные сервисы уже сделан (фоновые функции сброшены один раз).
    package static let aiCloudMigrated = "aiCloudMigrated"

    /// Один раз после перехода с Ollama: прежнее «включено» у фоновых функций было согласием на локальную модель,
    /// а не на отправку в облако, — забыть его (станет «выключено» по умолчанию). Дальше выбор человека сохраняется.
    /// Возвращает сброшенные ключи.
    @discardableResult
    package static func resetBackgroundAIAfterCloudMove(in defaults: UserDefaults = .standard) -> [String] {
        guard !defaults.bool(forKey: aiCloudMigrated) else { return [] }
        defaults.set(true, forKey: aiCloudMigrated)
        // Включённые: до `register()` значение может быть только сохранённым (своё «включено» времён Ollama).
        let enabled = aiBackgroundKeys.filter { defaults.bool(forKey: $0) }
        for key in aiBackgroundKeys { defaults.removeObject(forKey: key) }
        if !enabled.isEmpty { Log.ai.info("Фоновые функции ИИ выключены до явного включения: \(enabled.joined(separator: ", "), privacy: .public)") }
        return enabled
    }

    /// «Взгляд в камеру». Само включение не хранится: функция включается только вручную и только до выхода.
    /// Куда смотреть: "camera", "below", "point" (тогда углы gazePointYaw / gazePointPitch, градусы).
    package static let gazeTarget = "gazeTarget"
    package static let gazePointYaw = "gazePointYaw"
    package static let gazePointPitch = "gazePointPitch"
    /// Свобода движения: "low", "normal", "high".
    package static let gazeFreedom = "gazeFreedom"
    /// Калибровка: насколько экран ниже камеры (сдвиг радужки, доли полуширины глаза) и положение «в камеру» по горизонтали.
    package static let gazeScreenLift = "gazeScreenLift"
    package static let gazeBiasX = "gazeBiasX"
    package static let gazeCalibrated = "gazeCalibrated"
    /// Ползунок «Сила»: множитель поправки, 0…1,5.
    package static let gazeStrength = "gazeStrength"

    package static func register() {
        forgetRemovedKeys()
        resetBackgroundAIAfterCloudMove()
        UserDefaults.standard.register(defaults: [
            themeMode: "system",
            gazeTarget: "camera",
            gazePointYaw: 0.0,
            gazePointPitch: 0.0,
            gazeFreedom: "normal",
            gazeScreenLift: 0.22,
            gazeStrength: 1.0,
            gazeBiasX: 0.0,
            gazeCalibrated: false,
            cutPaste: true,
            cutPanel: true,
            winKeys: false,
            moonlightKeys: true,
            moonlightKeysQuit: "altF4",
            windowsAppKeys: false,
            windowsAppHidden: false,
            pcShowWake: false,
            pcPowerPanel: true,
            pcClipboard: true,
            pcClipboardAlways: false,
            pcClipboardKeepPasswords: true,
            pcLinks: true,
            smoothScroll: true,
            smoothSpeed: 1.0,
            smoothDuration: 0.35,
            dock: false,
            switcher: true,
            switcherModifier: "option",
            switcherPreviews: true,
            screenshot: true,
            screenshotDestination: "clipboard",
            screenshotStepsLayout: "auto",
            screenshotStepsEqualSize: true,
            screenshotStepsFrame: true,
            screenshotStepsTitles: true,
            screenshotStepsBadges: true,
            screenshotStepsArrows: false,
            screenshotFrameDefault: false,
            screenshotBackground: "sky",
            screenshotWindowSnap: false,
            recordingFormat: "mp4",
            recordingFPS: 30,
            recordingCursor: true,
            recordingAudio: false,
            recordingMicrophone: false,
            recordingCopy: true,
            finderHotKey: true,
            windowSnap: true,
            windowSnapDrag: true,
            windowSnapGap: 0,
            windowSnapModifier: "controlOption",
            appVolume: true,
            menuBarIcon: true,
            showInDock: false,
            focus: true,
            focusFollow: false,
            focusStrength: 0.6,
            shareAudio: true,
            shareAllowMarks: true,
            // Выключено, пока ведущий сам не включит: без этого зритель не видит другие его мониторы.
            shareAllowMonitorSwitch: false,
            shareServer: "https://mac-utils-relay.mako-62d.workers.dev",
            cheatSheetSticky: false,
            dropShelf: true,
            cheatSheet: true,
            cheatSheetDelay: 0.8,
            downloadsSort: false,
            downloadsTrashDays: 30,
            screenshotLibrary: true,
            screenshotLibrarySystem: false,
            screenshotLibraryClipboard: true,
            screenshotLibraryTrashDays: 0,
            qr: true,
            appInputSource: true,
            appInputRemember: true,
            breakReminder: false,
            breakInterval: 45,
            breakDuration: 20,
            warmScreen: false,
            warmStrength: 0.5,
            warmExternalStrength: 0.5,
            warmFrom: 21,
            warmTo: 7,
            warmMode: "schedule",
            warmManualOn: false,
            keepAwakeDuration: KeepAwakeDuration.indefinite.rawValue,
            annotate: true,
            windowPin: true,
            windowPinOpacity: 1.0,
            windowMemory: true,
            ai: true,
            aiProvider: "codex",
            aiFallback: false,
            aiFallbackSeconds: 20.0,
            aiFixText: true,
            aiShotNames: false,
            aiShotSearch: true,
            aiDownloads: true,
            aiDownloadsTags: false,
            aiTasks: true,
            aiCleanup: true,
            aiShelf: false,
            meetings: true,
            meetingsMicrophone: true,
            meetingsLanguage: "auto",
            meetingsEngine: "whisper",
            meetingsReport: false,
            layoutFix: true,
            layoutFixSwitchSource: false,
            autoUpdate: true,
            editorSkipFirst: true,
            editorSkipCount: 3,
            editorNewEncoding: "utf8", // TextEncoding.utf8.rawValue (тип остаётся в приложении: App Intents не берут перечисления из другого модуля)
            editorNewLineEnding: "lf", // LineEnding.lf.rawValue
            editorRestoreSession: true,
            editorAutosaveDrafts: true,
            editorWrap: false,
            editorZoom: 1.0,
            editorDollarPanel: true,
            editorInvisibles: false,
            editorBrackets: true,
            docAutocorrect: false,
            docSpelling: false,
            editorTabWidth: 4,
            playerRememberPosition: true,
            playerSeekStep: 5,
            playerKeepAwake: true,
            playerKeepPitch: true,
            playerVolume: 1.0,
            playerSubtitlesNearby: true,
            playerSubtitleSize: 1,
            playerSubtitleBackground: false,
            playerSkipAuto: false,
            playerNextEpisode: true,
            playerOpensShots: true,
        ])
    }

    package enum ScreenshotDestination: String {
        case clipboard, folder, both
    }

    package static var screenshotDestinationValue: ScreenshotDestination {
        ScreenshotDestination(rawValue: UserDefaults.standard.string(forKey: screenshotDestination) ?? "") ?? .clipboard
    }

    /// Папка для записей экрана (по умолчанию — папка снимков).
    package static var recordingDirectory: URL {
        if let path = UserDefaults.standard.string(forKey: recordingFolder), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return screenshotDirectory
    }

    package static var screenshotDirectory: URL {
        if let path = UserDefaults.standard.string(forKey: screenshotFolder), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
    }
}

/// Русское склонение по числу: 1 объект, 2 объекта, 5 объектов.
package func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
    let mod10 = n % 10, mod100 = n % 100
    if mod10 == 1 && mod100 != 11 { return one }
    if (2...4).contains(mod10) && !(12...14).contains(mod100) { return few }
    return many
}
