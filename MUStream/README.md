# MU Stream

Робочий стіл Windows-ПК у вікні Mac: приймає відео та звук від [Sunshine](https://github.com/LizardByte/Sunshine), надсилає клавіші й мишу.
Лише Apple silicon, macOS 15 і новіша.

*A small macOS client for Sunshine (Windows PC desktop in a Mac window), built on moonlight-common-c. GPL-3.0.
Build instructions are below; the code and comments are in Ukrainian.*

**Ліцензія — GPL-3.0** (`LICENSE`). Складники та їхні ліцензії — `THIRD_PARTY.md`, тексти ліцензій — `Vendor/`.

MU Stream — окрема програма. Її ж вкладено в Mac Utils (`Mac Utils.app/Contents/Helpers/MU Stream.app`): Mac Utils
запускає її окремим процесом і керує нею рядками JSON (`--control`). Коду Mac Utils тут немає, і MU Stream його не лінкує.

## Версії

Тег `v<версія>` — рівно той код, з якого зібрано MU Stream цієї версії (версія — `CFBundleShortVersionString` в `Info.plist`,
у Mac Utils — «Параметри → Windows-ПК → Робочий стіл ПК → О компоненте → Исходный код»).
Список: https://github.com/m-ruzhynskyi/mu-stream/tags

## Збірка

```bash
brew install openssl@3 opus
./build.sh          # build/MU Stream.app, підпис ad-hoc
swift test          # мережа — лише 127.0.0.1; вікна не показуються, звук не грає
```

OpenSSL і Opus з Homebrew зібрані під версію macOS, на якій їх встановлено, тож і програма працює від цієї версії.
Для випуску їх треба зібрати самим під старішу macOS.

## Будова

- `Vendor/` — moonlight-common-c, enet, nanors без змін; оновлення — `scripts/vendor.sh`.
- `Sources/MUStreamCore` — логіка без системи: стан сеансу, клавіші, протокол керування, розбір відповідей ПК.
- `Sources/CStreamGlue`, `Sources/MUStreamEngine` — запити до Sunshine, зв’язування, відео (VideoToolbox), звук (Opus).
- `Sources/MUStream` — вікна.

## Запуск

- без аргументів — вікно підключення: збережені ПК (назва, адреса, «зв’язано»), вибраний — той, до якого підключалися
  востаннє; «Додати ПК» додає й одразу підключає (PIN — першого разу), назва змінюється прямо в рядку, «Видалити…» з
  підтвердженням у вікні забуває й ключ зв’язування. Параметри — свої в кожного ПК, новий бере параметри останнього.
  Перший запуск із цим списком переносить збережену адресу й уже зв’язані ПК. Під керуванням Mac Utils списку немає;
- `--connect <адреса>` — одразу, з останніми параметрами;
- `--help`, `--self-test` — відповідь у термінал, без вікон, мережі та звуку;
- `--restore-keys` — повернути macOS сполучення мови й ⌥⌘D, якщо минулий запуск завершився, не повернувши їх (збій, примусове завершення), і вийти без вікон. Позначки свої в окремої копії (`held-keys.json`) і в копії під Mac Utils (`held-keys-mac-utils.json`, `--restore-keys --control`): одна копія не повертає сполучень, які тримає інша. Mac Utils запускає `--restore-keys --control`, коли після виходу MU Stream лишилася її позначка;
- `--control` — рядки JSON через stdin/stdout: команди `connect`, `disconnect`, `show`, `quit`, `lock`, `files-target`, `files-progress`; події `hello`, `state`, `stats`, `notice`, `closed`, `disconnect-requested`, `files-drag`, `files-dropped`, `files-cancel`, `keep-scale`
  - Файли з Finder: вікно сеансу передає Mac Utils лише шляхи й точку в координатах потоку (`files-drag`, `files-dropped`); підказку й прогрес пише Mac Utils (`files-target`, `files-progress`). Саму передачу робить Mac Utils, у MU Stream її немає. Окрема MU Stream файлів не приймає, лише підказує «Файли на ПК передає Mac Utils».
  (`Sources/MUStreamCore/ControlProtocol.swift`).

Під час сеансу ⌃⌥⇧Q відключає, ⌃⌥⇧F перемикає повний екран, ⌃⌥⇧M вмикає й вимикає захоплення миші — одне налаштування, воно зберігається (увімкнено: на весь екран захоплено одразу, у вікні — клацанням; повний екран сам його не вмикає; увімкнене, але ще не захоплене — ⌃⌥⇧M вимикає). «Завершити сеанс на ПК» у меню закриває робочий стіл на ПК.

Клавіші — як у Moonlight із Mac Utils: ⌘C → Ctrl+C, ⌘← → Home, ⌥← → Ctrl+←, ⌘ окремо — «Пуск», ⌥⇧ — Alt+Shift.
Сполучення мови Mac (типово ⌃Space, ⌃⌥Space) і ⌥⌘D, поки фокус у вікні з картинкою, забираються в macOS (лише на цей час,
налаштування не змінюються): мова перемикається на ПК (Win+Space), а не на Mac, ⌥⌘D — Win+D. На екрані блокування й
при перемиканні користувачів вони знову в macOS. Після SIGTERM/SIGINT MU Stream повертає їх сама, після збою — Mac Utils
(`--restore-keys`) або наступний запуск.

Чіткість: на весь екран, поки в ньому фокус, екран Mac перемикається в режим, де його пікселі — пікселі потоку
(«Більше місця» 3420×2224 → рідний 2560×1664 HiDPI, як у Moonlight); вихід, ⌘Tab, кінець сеансу чи програми — колишній режим.
Перемикається лише екран, на якому вікно, і лише в рідний режим панелі; якщо такого режиму немає, панель сеансу показує
«масштаб ×…». «Вікно → Не змінювати масштаб Mac» (типово вимкнено; є й у налаштуваннях Mac Utils) лишає режим екрана як є: на весь екран
кадри до пікселів екрана збільшує Metal (бікубічно, `SharpScaler.swift`), чіткіше за звичайне розтягування, але не 1:1. Не вдалося повернути
режим (екран зник) — повертається, щойно екрани знову з’явилися. У вікні — «Вікно → Реальний розмір (1:1)».
Бітрейт «Авто» рахується, як у Moonlight; «без 4:4:4» на панелі — ПК не дав 4:4:4.

Свій ключ і сертифікати зв’язаних ПК — `~/Library/Application Support/MU Stream/`, журнал — `~/Library/Logs/MU Stream/last.log`.
Файли Moonlight програма не читає.
