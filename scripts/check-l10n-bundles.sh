#!/bin/bash
# Переводы в собранном приложении (без запуска):
#   1. у каждого модуля с каталогом Sources/<Модуль>/Localizable.xcstrings — бандл MacUtils_<Модуль>.bundle в
#      Contents/Resources, с uk.lproj и en.lproj (у русского — только формы числа, его .lproj может не быть) и подписью;
#   2. с выбором языка (ключ MULanguages) — InfoPlist.strings uk/en/ru у приложения и «Инструментов», CFBundleLocalizations;
#      без него — никаких .lproj в главном бандле (иначе стандартные пункты AppKit сменили бы язык посреди русского).
#   scripts/check-l10n-bundles.sh ["build/Mac Utils.app"]
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/Mac Utils.app}"
RES="$APP/Contents/Resources"
TOOLS="$RES/Инструменты.app"
fail() { echo "::error::$*" >&2; exit 1; }
[[ -d "$APP" ]] || fail "нет $APP"

count=0
for catalog in Sources/*/Localizable.xcstrings; do
    [[ -e "$catalog" ]] || continue
    module="$(basename "$(dirname "$catalog")")"
    bundle="$RES/MacUtils_$module.bundle"
    [[ -d "$bundle" ]] || fail "нет $bundle (build.sh копирует MacUtils_*.bundle из папки сборки)"
    if grep -q '"localizations"' "$catalog"; then
        for lang in uk en; do
            compgen -G "$bundle/Contents/Resources/$lang.lproj/Localizable.strings*" >/dev/null \
                || fail "$module: в бандле нет $lang.lproj/Localizable.strings"
        done
    fi
    codesign --verify --strict "$bundle" 2>/dev/null || fail "$module: бандл переводов не подписан или изменён после подписи"
    count=$((count + 1))
done
(( count > 0 )) || fail "ни одного каталога строк в Sources/*/Localizable.xcstrings"
for bundle in "$RES"/MacUtils_*.bundle; do
    module="$(basename "$bundle" .bundle)"; module="${module#MacUtils_}"
    [[ -e "Sources/$module/Localizable.xcstrings" ]] || fail "лишний бандл $(basename "$bundle") (не модуль приложения с каталогом)"
done

if [[ "$(/usr/libexec/PlistBuddy -c "Print :MULanguages" "$APP/Contents/Info.plist" 2>/dev/null || true)" == true ]]; then
    for lang in uk en ru; do
        [[ -f "$RES/$lang.lproj/InfoPlist.strings" ]] || fail "нет $lang.lproj/InfoPlist.strings у приложения"
        [[ -f "$TOOLS/Contents/Resources/$lang.lproj/InfoPlist.strings" ]] || fail "нет $lang.lproj/InfoPlist.strings у «Инструментов»"
    done
    for plist in "$APP/Contents/Info.plist" "$TOOLS/Contents/Info.plist"; do
        [[ "$(plutil -extract CFBundleLocalizations json -o - "$plist" 2>/dev/null || true)" == '["uk","en","ru"]' ]] \
            || fail "CFBundleLocalizations в $plist — не [uk, en, ru]"
    done
    echo "переводы: бандлов модулей $count; выбор языка виден, тексты macOS — uk, en, ru"
else
    compgen -G "$RES/*.lproj" >/dev/null && fail "в главном бандле есть .lproj, а выбор языка скрыт"
    echo "переводы: бандлов модулей $count; выбор языка скрыт (тексты macOS — как в Info.plist)"
fi
