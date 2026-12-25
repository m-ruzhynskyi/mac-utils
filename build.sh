#!/bin/bash
# Собирает "Mac Utils.app" в ./build.
#   ./build.sh             — сборка (только arm64: Mac Utils работает только на Apple Silicon, M1 и новее)
#   ./build.sh --install   — сборка, копирование в /Applications и запуск
#   MU_RELEASE=1 ./build.sh — релизная версия и канал release (только CI, чистое дерево)
#   MU_TEST_BUILD=1 ./build.sh — тестовая сборка (только CI, .github/workflows/test-build.yml): версия последнего выпуска,
#                                ключ MUTestBuild; не выпуск, тег и релиз не создаются
#
# Подпись: SIGN_IDENTITY, иначе сертификат «Mac Utils Signing» из связки ключей,
# иначе ad-hoc (тогда macOS может сбрасывать разрешения после пересборки).
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Mac Utils"
EXECUTABLE="MacUtils"
INSTALL=0
for arg in "$@"; do
    case "$arg" in
        --install)   INSTALL=1 ;;
        --universal) echo "--universal больше нет: Mac Utils собирается только под arm64 (Apple Silicon), Intel не поддерживается" >&2; exit 1 ;;
        *) echo "Неизвестный параметр: $arg" >&2; exit 1 ;;
    esac
done
# Только Apple Silicon: сборка — под архитектуру этого Mac, и она должна быть arm64.
[[ "$(uname -m)" == arm64 ]] || { echo "Сборка только на Apple Silicon (arm64), а здесь $(uname -m)" >&2; exit 1; }

# Версию считаем до сборки: ошибка (грязное дерево в release, неверная линия) не должна тратить время на компиляцию.
VERSION_OUT="$(./scripts/version.sh)" || exit 1
version_field() { printf '%s\n' "$VERSION_OUT" | sed -n "s/^$1=//p" | head -1; }
V_SHORT="$(version_field SHORT)"; V_BUILD="$(version_field BUILD)"; V_CHANNEL="$(version_field CHANNEL)"
V_COMMIT="$(version_field COMMIT)"; V_SINCE="$(version_field SINCE)"; V_TEST="$(version_field TEST)"
[[ -n "$V_SHORT" && -n "$V_BUILD" && -n "$V_CHANNEL" ]] || { echo "version.sh вернул неполный вывод" >&2; exit 1; }

# Константы для метаданных App Intents (действия в «Командах») — scripts/appintents-metadata.sh.
INTENT_FLAGS=()
while IFS= read -r flag; do INTENT_FLAGS+=("$flag"); done < <(./scripts/appintents-metadata.sh flags)
swift build -c release "${INTENT_FLAGS[@]}"
BIN_DIR="$(swift build -c release "${INTENT_FLAGS[@]}" --show-bin-path)"

APP="build/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$EXECUTABLE" "$APP/Contents/MacOS/$EXECUTABLE"
# «Скрытый экран»: процесс-помощник держит виртуальный дисплей и прячет окна ИИ, если Mac Utils упадёт.
cp "$BIN_DIR/HiddenScreenHelper" "$APP/Contents/MacOS/HiddenScreenHelper"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Версия — из Info.plist (X.Y.0) и тегов, см. scripts/version.sh и docs/VERSIONING.md.
# Канал release — при MU_RELEASE=1 и у тестовой сборки (MU_TEST_BUILD=1); dev-сборка сама ничего не ставит (Updater).
PLIST="$APP/Contents/Info.plist"
plist_set() {  # <ключ> <значение> — добавить или заменить
    /usr/libexec/PlistBuddy -c "Set :$1 $2" "$PLIST" 2>/dev/null \
        || /usr/libexec/PlistBuddy -c "Add :$1 string $2" "$PLIST"
}
plist_set CFBundleShortVersionString "$V_SHORT"
plist_set CFBundleVersion "$V_BUILD"
plist_set MUReleaseChannel "$V_CHANNEL"
plist_set MUGitCommit "$V_COMMIT"
plist_set MUCommitsSinceRelease "$V_SINCE"
# Тестовая сборка: в интерфейсе — «1.11.1 · тест abc1234» (Updater.displayVersion), в остальном как выпуск.
[[ "$V_TEST" == "1" ]] && plist_set MUTestBuild 1
echo "Версия: $V_SHORT ($V_CHANNEL, $V_COMMIT${V_TEST:+, тестовая сборка})"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Значки документов (CFBundleTypeIconFile в Info.plist): рисуются при сборке, в git их нет. Проверка — те же файлы, что в plist.
swift scripts/make-doc-icons.swift "$APP/Contents/Resources"
./scripts/check-doc-icons.sh "$APP"
# Шрифты интерфейса (Manrope, JetBrains Mono — SIL OFL 1.1) с лицензиями; регистрируются при запуске (DSFonts).
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
# Модель точек глаза для «Взгляда в камеру» (MediaPipe Iris, Apache-2.0); компилируется при первом включении.
cp -R Resources/Models "$APP/Contents/Resources/Models"
# Лицензии сторонних библиотек (THIRD_PARTY.md).
cp -R Resources/Licenses "$APP/Contents/Resources/Licenses"
# Переводы интерфейса: каталог строк модуля — в MacUtils_<Модуль>.bundle (так же его называет SwiftPM), MUL10n ищет
# его здесь и читает JSON сам. Бандл собираем сами, а не копируем из .build: что SwiftPM кладёт для ресурса .copy,
# зависит от версии (6.3 — без Info.plist, такой бандл codesign не подписывает). Только модули приложения (Sources/*),
# не тестовые. Проверка — scripts/check-l10n-bundles.sh.
APP_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' Resources/Info.plist)"
for catalog in Sources/*/Localizable.xcstrings; do
    [[ -e "$catalog" ]] || continue
    module="$(basename "$(dirname "$catalog")")"
    l10n="$APP/Contents/Resources/MacUtils_$module.bundle/Contents"
    mkdir -p "$l10n/Resources"
    cp "$catalog" "$l10n/Resources/Localizable.xcstrings"
    plutil -create xml1 "$l10n/Info.plist"
    plutil -insert CFBundleIdentifier -string "$APP_ID.l10n.$module" "$l10n/Info.plist"
    plutil -insert CFBundleName -string "MacUtils_$module" "$l10n/Info.plist"
    plutil -insert CFBundlePackageType -string BNDL "$l10n/Info.plist"
    plutil -insert CFBundleInfoDictionaryVersion -string "6.0" "$l10n/Info.plist"
done

# Действия Mac Utils в «Командах» и фразы Siri: Contents/Resources/Metadata.appintents (до подписи).
./scripts/appintents-metadata.sh extract "$APP"

# Помощник «Сейчас играет» (грузится в системный perl — см. Helpers/NowPlaying.m).
clang -fobjc-arc -dynamiclib -arch arm64 -mmacosx-version-min=14.0 \
    -framework Foundation -framework AppKit Helpers/NowPlaying.m \
    -o "$APP/Contents/Resources/MUNowPlaying.dylib"

# Значок «Инструменты»: маленькое приложение внутри, Mac Utils копирует его в Программы.
TOOLS="$APP/Contents/Resources/Инструменты.app"
mkdir -p "$TOOLS/Contents/MacOS" "$TOOLS/Contents/Resources"
cp "$BIN_DIR/ToolsLauncher" "$TOOLS/Contents/MacOS/ToolsLauncher"
cp Resources/ToolsLauncher-Info.plist "$TOOLS/Contents/Info.plist"
cp Resources/ToolsIcon.icns "$TOOLS/Contents/Resources/ToolsIcon.icns"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")" "$TOOLS/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist")" "$TOOLS/Contents/Info.plist"

# Языки интерфейса (uk, en, ru): тексты macOS на трёх языках (разрешения, имя «Инструментов»; папка остаётся
# Инструменты.app), действия в «Командах» и CFBundleLocalizations — по ним macOS переводит и свои пункты AppKit.
for lang in uk en ru; do
    mkdir -p "$APP/Contents/Resources/$lang.lproj" "$TOOLS/Contents/Resources/$lang.lproj"
    cp "Resources/Localization/MacUtils/$lang.lproj/InfoPlist.strings" "$APP/Contents/Resources/$lang.lproj/"
    cp "Resources/Localization/Tools/$lang.lproj/InfoPlist.strings" "$TOOLS/Contents/Resources/$lang.lproj/"
    # Действия в «Командах» (App Intents): тексты читает приложение «Команды» по языку системы; ru — сам ключ.
    if [[ "$lang" != ru ]]; then
        cp Resources/Localization/Intents/"$lang".lproj/*.strings "$APP/Contents/Resources/$lang.lproj/"
    fi
done
for plist in "$PLIST" "$TOOLS/Contents/Info.plist"; do
    /usr/libexec/PlistBuddy -c "Delete :CFBundleLocalizations" "$plist" 2>/dev/null || true
    /usr/libexec/PlistBuddy -c "Add :CFBundleLocalizations array" -c "Add :CFBundleLocalizations: string uk" \
        -c "Add :CFBundleLocalizations: string en" -c "Add :CFBundleLocalizations: string ru" "$plist"
done
/usr/libexec/PlistBuddy -c "Add :LSHasLocalizedDisplayName bool true" "$TOOLS/Contents/Info.plist"

# MU Stream — встроенный «Рабочий стол ПК»: отдельная программа под GPL-3.0 (папка MUStream/, своя сборка, нужны
# `brew install openssl@3 opus`). Mac Utils запускает её процессом и говорит с ней JSON через stdin/stdout — кода MU Stream
# в бинарнике Mac Utils нет. Собирается всегда; MU_SKIP_STREAM=1 — только для быстрой локальной сборки без неё
# (тогда в настройках остаётся лишь Moonlight).
if [[ "${MU_SKIP_STREAM:-0}" != 1 ]]; then
    (cd MUStream && SIGN_IDENTITY=- ./build.sh) || { echo "MU Stream не собралась (brew install openssl@3 opus)" >&2; exit 1; }
    mkdir -p "$APP/Contents/Helpers"
    cp -R "MUStream/build/MU Stream.app" "$APP/Contents/Helpers/MU Stream.app"
fi

# Постоянная подпись «Mac Utils Signing» (см. scripts/make-signing-cert.sh) — тогда
# macOS не сбрасывает разрешения после пересборки и автообновления.
IDENTITY="${SIGN_IDENTITY:-}"
EXPLICIT_IDENTITY=0
[[ -n "$IDENTITY" ]] && EXPLICIT_IDENTITY=1
if [[ -z "$IDENTITY" ]] && security find-certificate -c "Mac Utils Signing" >/dev/null 2>&1; then
    IDENTITY="Mac Utils Signing"
fi
# Hardened Runtime (`--options runtime`): другая программа на этом Mac не может внедрить библиотеку (DYLD_INSERT_LIBRARIES) или
# взять task port и пользоваться разрешениями Mac Utils. Entitlements — минимум (микрофон, Apple Events); подпись та же,
# designated requirement не меняется — разрешения не сбрасываются.
ENTITLEMENTS="Resources/MacUtils.entitlements"
sign() { codesign --force --options runtime --sign "$1" "${@:2}"; }
# Вложенное подписывается первым, затем внешнее. Бандлы переводов SwiftPM подписывает ad-hoc — переподписываем той же
# подписью, что и приложение.
sign_all() {
    local id="$1" bundle
    # MU Stream — своим бандлом, той же подписью (Hardened Runtime у неё свой, без entitlements Mac Utils).
    if [[ -d "$APP/Contents/Helpers/MU Stream.app" ]]; then
        sign "$id" "$APP/Contents/Helpers/MU Stream.app" || return 1
    fi
    sign "$id" "$APP/Contents/Resources/MUNowPlaying.dylib" || return 1
    sign "$id" "$APP/Contents/MacOS/HiddenScreenHelper" || return 1
    for bundle in "$APP"/Contents/Resources/MacUtils_*.bundle; do
        [[ -d "$bundle" ]] || continue
        sign "$id" "$bundle" || return 1
    done
    sign "$id" "$TOOLS" || return 1
    sign "$id" --entitlements "$ENTITLEMENTS" "$APP"
}
if [[ -n "$IDENTITY" ]] && sign_all "$IDENTITY"; then
    echo "Подписано: $IDENTITY"
else
    # SIGN_IDENTITY задан явно (релиз) — молчаливый ad-hoc оставил бы пользователей без автообновления.
    if (( EXPLICIT_IDENTITY )); then
        echo "Не удалось подписать «$IDENTITY» (SIGN_IDENTITY задан явно), ad-hoc не подставляю" >&2
        exit 1
    fi
    [[ -n "$IDENTITY" ]] && echo "Не удалось подписать «$IDENTITY», подписываю ad-hoc" >&2
    sign_all - || exit 1
fi
echo "Готово: $APP ($(du -sh "$APP" | cut -f1))"

if (( INSTALL )); then
    # Сторож убранных окон принял бы замену программы за падение и запустил бы её посреди копирования.
    pkill -f "Mac Utils/parked-windows.json" 2>/dev/null || true
    pkill -x "$EXECUTABLE" 2>/dev/null || true
    # Ждём, пока старый процесс завершится: иначе `open` падает с ошибкой -600.
    for _ in {1..50}; do pgrep -x "$EXECUTABLE" >/dev/null || break; sleep 0.1; done
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$APP" "/Applications/"
    touch "/Applications/$APP_NAME.app"  # обновить иконку в Finder
    open "/Applications/$APP_NAME.app"
    echo "Установлено в /Applications"
fi
