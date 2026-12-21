#!/bin/bash
# Граница GPL: в коде Mac Utils нет moonlight-common-c и enet — они только внутри вложенной MU Stream.app (GPL-3.0).
# Проверяются все Mach-O в бандле, кроме Contents/Helpers/MU Stream.app. Ошибка самого nm — тоже провал, а не «чисто».
# Использование: scripts/check-gpl-symbols.sh "build/Mac Utils.app"
set -euo pipefail
APP="${1:?путь к .app}"
[[ -d "$APP" ]] || { echo "::error::Нет бандла $APP" >&2; exit 1; }
PATTERN=' _(LiStartConnection|LiStopConnection|LiSendMouseMoveEvent|LiSendKeyboardEvent|enet_host_create|enet_peer_send)$'
FAIL=0
COUNT=0
while IFS= read -r -d '' file; do
    file -b "$file" | grep -q "Mach-O" || continue
    COUNT=$((COUNT + 1))
    if ! syms="$(nm -U "$file")"; then
        echo "::error::nm не прочитал ${file#"$APP"/}" >&2
        FAIL=1
        continue
    fi
    if found="$(grep -E "$PATTERN" <<<"$syms")"; then
        echo "::error::Код moonlight-common-c/enet (GPL-3.0) в ${file#"$APP"/}: $(tr '\n' ' ' <<<"$found")" >&2
        FAIL=1
    else
        echo "без GPL: ${file#"$APP"/}"
    fi
done < <(find "$APP" -path "$APP/Contents/Helpers/MU Stream.app" -prune -o -type f \( -perm -u+x -o -name '*.dylib' \) -print0)
(( COUNT > 0 )) || { echo "::error::В $APP нет исполняемого кода" >&2; exit 1; }
exit "$FAIL"
