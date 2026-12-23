// swift-tools-version:5.9
import PackageDescription

// Склейка снимков перебирает пиксели кадров: в debug — тоже с оптимизацией (как в выпуске). Без неё её тесты занимали
// больше половины времени CI. `@testable` и проверки переполнения остаются.
let optimizedInDebug: [SwiftSetting] = [.unsafeFlags(["-O"], .when(configuration: .debug))]

let package = Package(
    name: "MacUtils",
    platforms: [.macOS(.v14)],
    // Единственная внешняя зависимость: libsodium (ISC) — только ristretto255 для сопряжения MU Link v2, её нет в CryptoKit.
    // Версия закреплена точно, коммит — в Package.resolved. Лицензия — Resources/Licenses, список — THIRD_PARTY.md.
    dependencies: [.package(url: "https://github.com/jedisct1/swift-sodium.git", exact: "0.12.0")],
    targets: [
        // Языки интерфейса (uk, en, ru): выбранный язык, строки из каталогов модулей без перезапуска. Ни от чего не зависит.
        .target(
            name: "MUL10n",
            path: "Sources/MUL10n"
        ),
        // Общее для всех функций: настройки, журнал, горячие клавиши, разрешения. Функций не знает.
        .target(
            name: "MUCore",
            dependencies: ["MUL10n"],
            path: "Sources/MUCore",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // Оформление: токены, компоненты, окна-панели. Функций не знает.
        .target(
            name: "MUDesign",
            dependencies: ["MUCore", "MUL10n"],
            path: "Sources/MUDesign",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // Каталог «Функции»: какие функции включены, их выключатели, поиск и перенос настроек. Функции о нём не знают —
        // список описаний собирает приложение.
        .target(
            name: "MUFeatureCatalog",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUFeatureCatalog",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUCutPaste",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUCutPaste",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUWinKeys",
            dependencies: ["MUCore", "MUDesign"],
            path: "Sources/MUWinKeys"
        ),
        // «Подсказчик на встрече»: расшифровка, поиск вопросов, ответы ИИ в невидимой панели. ИИ и звук — через границы-протоколы.
        .target(
            name: "MUCopilot",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUCopilot",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUFocus",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUFocus",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUSmoothScroll",
            dependencies: ["MUCore", "MUDesign"],
            path: "Sources/MUSmoothScroll"
        ),
        .target(
            name: "MUAppSwitcher",
            dependencies: ["MUCore", "MUDesign"],
            path: "Sources/MUAppSwitcher"
        ),
        .target(
            name: "MUUninstaller",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUUninstaller",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUMusic",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUMusic",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUWellbeing",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUWellbeing",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUAppInputSource",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUAppInputSource",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUMeetings",
            dependencies: ["MUL10n", "MUCore", "MUDesign", "MUAIBackend"],
            path: "Sources/MUMeetings",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUQR",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUQR",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUUpdate",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUUpdate",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // Core Audio: тапы процессов, агрегатные устройства, громкость. Общее для «Громкости» и «Трансляции».
        .target(
            name: "MUAudio",
            dependencies: ["MUL10n", "MUCore"],
            path: "Sources/MUAudio",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // ИИ: ChatGPT (Codex) или Claude через их программы на этом Mac. Общее для функций с ИИ.
        .target(
            name: "MUAIBackend",
            dependencies: ["MUL10n", "MUCore"],
            path: "Sources/MUAIBackend",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MULayoutFix",
            dependencies: ["MUCore", "MUDesign"],
            path: "Sources/MULayoutFix"
        ),
        .target(
            name: "MUAppVolume",
            dependencies: ["MUL10n", "MUCore", "MUDesign", "MUAudio"],
            path: "Sources/MUAppVolume",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUWindowSnap",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUWindowSnap",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUAI",
            dependencies: ["MUL10n", "MUCore", "MUDesign", "MUAIBackend"],
            path: "Sources/MUAI",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUDownloadsSorter",
            dependencies: ["MUL10n", "MUCore", "MUDesign", "MUAIBackend"],
            path: "Sources/MUDownloadsSorter",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUDropShelf",
            dependencies: ["MUL10n", "MUCore", "MUDesign", "MUAIBackend"],
            path: "Sources/MUDropShelf",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // Удалённые подключения: вся логика без зависимости от приложения и других модулей
        // (см. .audit/task-remote-connections.md).
        .target(
            name: "MURemoteConnections",
            dependencies: ["MUL10n"],
            path: "Sources/MURemoteConnections",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUCheatSheet",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUCheatSheet",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUAnnotate",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUAnnotate",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUScreenShare",
            dependencies: ["MUL10n", "MUCore", "MUDesign", "MUAudio"],
            path: "Sources/MUScreenShare",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUScreenshot",
            dependencies: ["MUL10n", "MUCore", "MUDesign", "MUAIBackend", "MUDownloadsSorter", "MUSmoothScroll"],
            path: "Sources/MUScreenshot",
            resources: [.copy("Localizable.xcstrings")],
            swiftSettings: optimizedInDebug
        ),
        .target(
            name: "MUVideoPlayer",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUVideoPlayer",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // «Скрытый экран»: виртуальный дисплей для окон ИИ + окно-зеркало, которого нет в демонстрации экрана.
        // ДБЖ ПК (MOON-7): состояние из MU Link (даёт приложение), уведомления, окно «Пропал свет», «Выключить ПК сейчас».
        // Общий буфер Mac ↔ ПК (MOON-1): что и когда передавать, без петель; MU Link подключает приложение.
        // Ссылки Mac → ПК (MOON-5): разбор и проверка ссылки, очередь «Открыть, когда вернётся», поле; MU Link — от приложения.
        .target(
            name: "MUPCLinks",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUPCLinks",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // Скрытый запуск MU Stream (отдельная программа под GPL-3.0, папка MUStream/). Её код сюда не линкуется.
        .target(
            name: "MUMoonlightStream",
            path: "Sources/MUMoonlightStream"
        ),
        .target(
            name: "MUPCClipboard",
            dependencies: ["MUL10n", "MUCore"],
            path: "Sources/MUPCClipboard",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUPCPower",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUPCPower",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUPower",
            dependencies: ["MUL10n", "MUDesign"],
            path: "Sources/MUPower",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUMoonlightKeys",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUMoonlightKeys",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUHiddenScreen",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUHiddenScreen",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUTextEditor",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUTextEditor",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // «Взгляд в камеру»: поправка взгляда (MediaPipe Iris в Core ML) и свой сервер Syphon для OBS.
        // Криптография MU Link v2: CPace, журнал, ключи, запечатанные записи. Только склейка CryptoKit и libsodium по спецификации.
        .target(
            name: "MULinkCrypto",
            dependencies: [.product(name: "Clibsodium", package: "swift-sodium")],
            path: "Sources/MULinkCrypto"
        ),
        // MU Link: прямой канал Mac Utils ↔ Mac Utils Share на ПК через Tailscale (docs/mu-link-protocol.md). Mac только подключается.
        .target(
            name: "MULink",
            dependencies: ["MUL10n", "MUCore", "MUDesign", "MULinkCrypto"],
            path: "Sources/MULink",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // ПК в строке меню (MOON-3): статус ПК (порт Moonlight, Tailscale только для чтения, MU Link от приложения),
        // окна «пропал / снова в сети», «Подключить в Moonlight». От MU Link и других функций не зависит.
        .target(
            name: "MUPCStatus",
            dependencies: ["MUL10n", "MUDesign"],
            path: "Sources/MUPCStatus",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // «Рабочий стол ПК» (MOON-6): Moonlight с пресетом на нужном мониторе, плашка стрима, «Отключиться» с блокировкой.
        // Поверх MUPCStatus (статус и адрес ПК); MU Link и клавиши Moonlight — через протоколы, связка в приложении.
        .target(
            name: "MUPCDesktop",
            dependencies: ["MUL10n", "MUCore", "MUDesign", "MUPCStatus"],
            path: "Sources/MUPCDesktop",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // Mac как пульт RDP (этап ③): несколько ПК, «Подключиться» (.rdp в Windows App), состояние ПК в меню.
        // MU Link и проверка порта — через данные от приложения (`PCRemoteInfo`), связка в приложении.
        .target(
            name: "MUPCRemote",
            dependencies: ["MUL10n", "MUDesign"],
            path: "Sources/MUPCRemote",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // «Подключаться без окна Windows App» (winapp-hidden-1212): .rdp в фоне и скрытым, Connection Center закрывается через
        // Accessibility, после сеанса Windows App выходит сам. Заголовки окон Windows App и «Подключиться» — связка в приложении.
        .target(
            name: "MUWindowsAppQuiet",
            dependencies: ["MUCore"],
            path: "Sources/MUWindowsAppQuiet"
        ),
        // Файлы Mac → ПК (MOON-4): сбор пакета, прогресс, перетаскивание. Транспорт (MU Link) — через протокол, связка в приложении.
        .target(
            name: "MUPCFiles",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUPCFiles",
            resources: [.copy("Localizable.xcstrings")]
        ),
        .target(
            name: "MUGaze",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUGaze",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // «Зима»: снег, сугробы на окнах и Доке, гирлянда под строкой меню. Окна, Док, питание — через протоколы.
        .target(
            name: "MUWinter",
            dependencies: ["MUL10n", "MUCore"],
            path: "Sources/MUWinter",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // Свой Dock: панель на каждом экране с программами, у которых на нём есть окно, выбор окна и системная корзина.
        .target(
            name: "MUDock",
            dependencies: ["MUL10n", "MUCore", "MUDesign"],
            path: "Sources/MUDock",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // Виджеты Dock: «Мини-окно» и «Монитор». Показания — через протокол, связка в приложении.
        .target(
            name: "MUDockWidgets",
            dependencies: ["MUL10n", "MUCore", "MUDesign", "MUDock"],
            path: "Sources/MUDockWidgets",
            resources: [.copy("Localizable.xcstrings")]
        ),
        // Тема интерфейса: «Как в системе» / «Светлая» / «Тёмная» (NSApp.appearance, выбор в UserDefaults).
        .target(
            name: "MUTheme",
            dependencies: ["MUCore"],
            path: "Sources/MUTheme"
        ),
        .executableTarget(
            name: "MacUtils",
            dependencies: ["MUL10n", "MUCore", "MUDesign", "MUFeatureCatalog", "MUCutPaste", "MUWinKeys", "MUCopilot", "MUFocus", "MUSmoothScroll", "MUAppSwitcher", "MUUninstaller", "MUMusic", "MUWellbeing", "MUAppInputSource", "MUMeetings", "MUQR", "MUUpdate", "MUAudio", "MULayoutFix", "MUAppVolume", "MUWindowSnap", "MUAI", "MUDownloadsSorter", "MUDropShelf", "MURemoteConnections", "MUCheatSheet", "MUAnnotate", "MUScreenShare", "MUScreenshot", "MUVideoPlayer", "MUTextEditor", "MUGaze", "MULink", "MUAIBackend", "MUHiddenScreen", "MUMoonlightKeys", "MUPCStatus", "MUPCPower", "MUPCDesktop", "MUPCClipboard", "MUPCFiles", "MUPCLinks", "MUPCRemote", "MUWindowsAppQuiet", "MUPower", "MUWinter", "MUDock", "MUDockWidgets", "MUTheme", "MUMoonlightStream"],
            path: "Sources/MacUtils",
            // Каталог строк — как есть: MUL10n читает его сам (компиляция в .lproj зависит от версии SwiftPM).
            resources: [.copy("Localizable.xcstrings")]
        ),
        // Процесс-помощник «Скрытого экрана»: держит виртуальный дисплей и прячет программы ИИ, если Mac Utils упала.
        .executableTarget(
            name: "HiddenScreenHelper",
            dependencies: ["MUHiddenScreen"],
            path: "Sources/HiddenScreenHelper"
        ),
        .executableTarget(
            name: "ToolsLauncher",
            path: "Sources/ToolsLauncher"
        ),
        .testTarget(
            name: "MUL10nTests",
            dependencies: ["MUL10n"],
            path: "Tests/MUL10nTests",
            resources: [.copy("Fixtures/Localizable.xcstrings")]
        ),
        .testTarget(
            name: "MUFeatureCatalogTests",
            dependencies: ["MUFeatureCatalog", "MUDesign"],
            path: "Tests/MUFeatureCatalogTests"
        ),
        .testTarget(
            name: "MUMoonlightStreamTests",
            dependencies: ["MUMoonlightStream"],
            path: "Tests/MUMoonlightStreamTests"
        ),
        .testTarget(
            name: "MUPCLinksTests",
            dependencies: ["MUPCLinks"],
            path: "Tests/MUPCLinksTests"
        ),
        .testTarget(
            name: "MUPCClipboardTests",
            dependencies: ["MUPCClipboard"],
            path: "Tests/MUPCClipboardTests"
        ),
        .testTarget(
            name: "MUPowerTests",
            dependencies: ["MUPower"],
            path: "Tests/MUPowerTests"
        ),
        .testTarget(
            name: "MUPCPowerTests",
            dependencies: ["MUPCPower"],
            path: "Tests/MUPCPowerTests"
        ),
        .testTarget(
            name: "MUMoonlightKeysTests",
            dependencies: ["MUMoonlightKeys", "MUCore"],
            path: "Tests/MUMoonlightKeysTests"
        ),
        .testTarget(
            name: "MUHiddenScreenTests",
            dependencies: ["MUHiddenScreen"],
            path: "Tests/MUHiddenScreenTests"
        ),
        // MU Link: свои тесты, без приложения (двойник ПК на 127.0.0.1, общие векторы Tests/Fixtures/mu-link).
        .testTarget(
            name: "MULinkCryptoTests",
            dependencies: ["MULinkCrypto"],
            path: "Tests/MULinkCryptoTests"
        ),
        .testTarget(
            name: "MULinkTests",
            dependencies: ["MULink", "MULinkCrypto", "MUCore"],
            path: "Tests/MULinkTests"
        ),
        .testTarget(
            name: "MUWindowsAppQuietTests",
            dependencies: ["MUWindowsAppQuiet"],
            path: "Tests/MUWindowsAppQuietTests"
        ),
        .testTarget(
            name: "MUPCRemoteTests",
            dependencies: ["MUPCRemote", "MUL10n"],
            path: "Tests/MUPCRemoteTests"
        ),
        .testTarget(
            name: "MUPCDesktopTests",
            dependencies: ["MUPCDesktop", "MUPCStatus", "MUCore"],
            path: "Tests/MUPCDesktopTests"
        ),
        .testTarget(
            name: "MUPCFilesTests",
            dependencies: ["MUPCFiles", "MUCore"],
            path: "Tests/MUPCFilesTests"
        ),
        .testTarget(
            name: "MUPCStatusTests",
            dependencies: ["MUPCStatus"],
            path: "Tests/MUPCStatusTests"
        ),
        .testTarget(
            name: "MUThemeTests",
            dependencies: ["MUTheme", "MUCore"],
            path: "Tests/MUThemeTests"
        ),
        .testTarget(
            name: "MUDockTests",
            dependencies: ["MUDock", "MUCore"],
            path: "Tests/MUDockTests"
        ),
        .testTarget(
            name: "MUDockWidgetsTests",
            dependencies: ["MUDockWidgets", "MUDock", "MUCore"],
            path: "Tests/MUDockWidgetsTests"
        ),
        .testTarget(
            name: "MUWinterTests",
            dependencies: ["MUWinter", "MUCore"],
            path: "Tests/MUWinterTests"
        ),
        .testTarget(
            name: "MURemoteConnectionsTests",
            dependencies: ["MURemoteConnections", "MUL10n"],
            path: "Tests/MURemoteConnectionsTests"
        ),
        .testTarget(
            name: "MacUtilsTests",
            dependencies: ["MacUtils", "MUCore", "MUL10n", "MUDesign", "MUFeatureCatalog", "MUCutPaste", "MUWinKeys", "MUHiddenScreen", "MUCopilot", "MUFocus", "MUSmoothScroll", "MUAppSwitcher", "MUUninstaller", "MUMusic", "MUWellbeing", "MUAppInputSource", "MUMeetings", "MUQR", "MUUpdate", "MUAudio", "MULayoutFix", "MUAppVolume", "MUWindowSnap", "MUAI", "MUDownloadsSorter", "MUDropShelf", "MURemoteConnections", "MUCheatSheet", "MUAnnotate", "MUScreenShare", "MUScreenshot", "MUVideoPlayer", "MUTextEditor", "MUGaze", "MUAIBackend", "MULink", "MUPCStatus", "MUPCPower", "MUPCDesktop", "MUPCClipboard", "MUPCFiles", "MUPCLinks", "MUPCRemote", "MUMoonlightKeys", "MUPower", "MUWinter", "MUDock", "MUDockWidgets", "MUMoonlightStream"],
            path: "Tests/MacUtilsTests"
        ),
    ]
)
