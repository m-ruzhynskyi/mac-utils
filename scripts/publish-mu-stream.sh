#!/bin/bash
# Публикация исходного кода MU Stream (папка MUStream/, GPL-3.0) в открытый репозиторий m-ruzhynskyi/mu-stream.
# В открытом репозитории своя история без истории Mac Utils: каждая версия — один коммит «MU Stream X.Y.Z» и тег vX.Y.Z,
# ровно тот код, из которого собрана MU Stream этой версии (версия — CFBundleShortVersionString в MUStream/Info.plist).
#
#   scripts/publish-mu-stream.sh <папка клона mu-stream> [--push]
#
# Без --push только готовит коммит и тег в клоне (можно посмотреть `git -C <клон> show --stat`).
# Перед коммитом проверяет выгрузку: ключи и сертификаты, файлы пары, адреса и имена, которых в открытом коде быть не должно.
# Свои имена хостов и адреса проверки — в MU_PUBLISH_DENY (регулярное выражение, в репозиторий не попадает).
# Автор коммита — GIT_AUTHOR_NAME/GIT_AUTHOR_EMAIL окружения (лучше адрес noreply GitHub), иначе — настройка git клона.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLONE="${1:?папка клона mu-stream}"
PUSH="${2:-}"
[[ -d "$CLONE/.git" ]] || { echo "Нет git-репозитория в $CLONE (git clone https://github.com/m-ruzhynskyi/mu-stream или git init -b main)" >&2; exit 1; }
# Клон перед коммитом очищается целиком (кроме .git): только клон mu-stream, не Mac Utils и не папка вокруг неё.
CLONE_REAL="$(cd "$CLONE" && pwd -P)"
ROOT_REAL="$(cd "$ROOT" && pwd -P)"
case "$CLONE_REAL/" in
    "$ROOT_REAL/"*) echo "$CLONE — это репозиторий Mac Utils или папка внутри него" >&2; exit 1 ;;
esac
case "$ROOT_REAL/" in
    "$CLONE_REAL/"*) echo "$CLONE содержит репозиторий Mac Utils" >&2; exit 1 ;;
esac
ORIGIN="$(git -C "$CLONE" remote get-url origin 2>/dev/null || true)"
if [[ -n "$ORIGIN" ]]; then
    [[ "$ORIGIN" =~ ^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)m-ruzhynskyi/mu-stream(\.git)?$ ]] || { echo "origin клона — $ORIGIN, а не github.com/m-ruzhynskyi/mu-stream" >&2; exit 1; }
elif [[ -n "$(git -C "$CLONE" rev-parse -q --verify HEAD 2>/dev/null)" ]]; then
    echo "У клона нет origin, но есть история: это не новый клон mu-stream" >&2; exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT/MUStream/Info.plist")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$VERSION" != 0.0.0 ]] || { echo "Версия MU Stream «$VERSION» — не X.Y.Z" >&2; exit 1; }
TAG="v$VERSION"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK" "$WORK.tag"' EXIT
# Только закоммиченное: незакоммиченные правки, .build и build/ в выгрузку не попадают.
git -C "$ROOT" archive HEAD:MUStream | tar -x -C "$WORK"

scan() {
    local dir="$1" found=0
    # Настоящие ключи и сертификаты (в коде допустимы лишь упоминания вроде contains("BEGIN CERTIFICATE")).
    if grep -rIl -- "-----BEGIN" "$dir" | grep -v "/Vendor/"; then echo "::error::PEM-блок в выгрузке" >&2; found=1; fi
    if find "$dir" \( -iname "pairing.json" -o -iname "*.pem" -o -iname "*.p12" -o -iname "*.key" -o -iname "*.crt" -o -iname "*.mobileprovision" \) | grep .; then
        echo "::error::Файлы ключей или пары в выгрузке" >&2; found=1
    fi
    # IPv4: только служебные и документационные (RFC 5737), диапазоны Tailscale из кода и одна придуманная домашняя
    # адрес в тесте (192.168.1.2). Остальные адреса частных сетей (192.168/16, 10/8, 172.16/12) — как правило, настоящие.
    local allowed='^(127\.0\.0\.1|0\.0\.0\.0|255\.255\.255\.255|192\.0\.2\.[0-9]+|198\.51\.100\.[0-9]+|203\.0\.113\.[0-9]+|100\.(64|128)\.0\.[0-9]+|192\.168\.1\.2|3\.23\.0\.74)$'
    local private='^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)'
    local ips
    ips="$(grep -rIohE '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b' --exclude-dir=Vendor "$dir" | sort -u | grep -vE "$allowed" || true)"
    if [[ -n "$ips" ]]; then
        local lan
        lan="$(grep -E "$private" <<<"$ips" || true)"
        [[ -n "$lan" ]] && echo "::error::Адреса частных сетей: $(tr '\n' ' ' <<<"$lan")" >&2
        echo "::error::Адреса в выгрузке: $(tr '\n' ' ' <<<"$ips")" >&2; found=1
    fi
    # Домашние пути, почта, имена ПК Windows, адреса Tailscale (кроме example), свои запреты.
    local deny='/Users/|@(gmail|icloud|me|outlook|yahoo|ukr)\.|DESKTOP-[A-Z0-9]+|[a-z0-9-]+\.(tail[0-9a-f]+)\.ts\.net'
    [[ -n "${MU_PUBLISH_DENY:-}" ]] && deny="$deny|$MU_PUBLISH_DENY"
    # Имя пользователя и имена этого Mac — всегда (точки и прочее — буквально).
    local name
    for name in "$(id -un)" "$(scutil --get ComputerName 2>/dev/null || true)" "$(scutil --get LocalHostName 2>/dev/null || true)"; do
        [[ ${#name} -ge 3 ]] && deny="$deny|$(printf '%s' "$name" | sed 's/[][\.^$*+?(){}|/]/\\&/g')"
    done
    if grep -rInE "$deny" --exclude-dir=Vendor "$dir"; then echo "::error::Личные данные в выгрузке" >&2; found=1; fi
    return "$found"
}
scan "$WORK"

# Обязательное для GPL: лицензия, складники, инструкция по сборке.
for need in LICENSE THIRD_PARTY.md README.md build.sh Vendor/moonlight-common-c/LICENSE.txt; do
    [[ -f "$WORK/$need" ]] || { echo "Нет $need" >&2; exit 1; }
done

if git -C "$CLONE" rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    # Тот же тег — только тот же код: иначе версию MU Stream надо поднять.
    git -C "$CLONE" archive "$TAG" | tar -x -C "$(mkdir -p "$WORK.tag" && echo "$WORK.tag")"
    if diff -rq "$WORK" "$WORK.tag" >/dev/null; then echo "$TAG уже опубликован, код тот же"; rm -rf "$WORK.tag"; exit 0; fi
    rm -rf "$WORK.tag"
    echo "$TAG уже есть с другим кодом — поднимите CFBundleShortVersionString в MUStream/Info.plist" >&2
    exit 1
fi

# Клон = выгрузка (кроме .git).
find "$CLONE" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
cp -R "$WORK/." "$CLONE/"
git -C "$CLONE" add -A
git -C "$CLONE" commit -q -m "MU Stream $VERSION"
git -C "$CLONE" tag -a "$TAG" -m "MU Stream $VERSION"
echo "Готово: $(git -C "$CLONE" rev-parse --short HEAD) $TAG ($(git -C "$CLONE" ls-files | wc -l | tr -d ' ') файлов)"
if [[ "$PUSH" == "--push" ]]; then
    git -C "$CLONE" push origin HEAD:main "$TAG"
fi
