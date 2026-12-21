#!/bin/bash
# Збирає build/MU Stream.app (лише arm64). Потрібні Xcode і Homebrew: openssl@3, opus.
# Підпис ad-hoc; інший — SIGN_IDENTITY="…" ./build.sh. Нічого не встановлює; запускає лише --self-test (без вікон і мережі).
set -euo pipefail
cd "$(dirname "$0")"
openssl="${MUSTREAM_OPENSSL:-/opt/homebrew/opt/openssl@3}"
opus="${MUSTREAM_OPUS:-/opt/homebrew/opt/opus}"
for lib in "$openssl/lib/libssl.a" "$openssl/lib/libcrypto.a" "$opus/lib/libopus.a"; do
    [[ -f "$lib" ]] || { echo "Немає $lib — brew install openssl@3 opus" >&2; exit 1; }
done

swift build -c release --arch arm64 --product MUStream -j "${JOBS:-4}"
binary="$(swift build -c release --arch arm64 --show-bin-path)/MUStream"
app="build/MU Stream.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Licenses"
cp "$binary" "$app/Contents/MacOS/MUStream"
cp Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/"

# Бібліотеки Homebrew зібрані під конкретну macOS; на старішій програма не має запускатися.
minos="$(otool -l "$openssl/lib/libcrypto.a" | awk '/minos/ && !seen { seen = $2 } END { print seen }')"
current="$(/usr/libexec/PlistBuddy -c "Print LSMinimumSystemVersion" "$app/Contents/Info.plist")"
if [[ "$(printf '%s\n%s\n' "$minos" "$current" | sort -V | tail -1)" == "$minos" ]]; then
    /usr/libexec/PlistBuddy -c "Set LSMinimumSystemVersion $minos" "$app/Contents/Info.plist"
fi

# GPL-3.0 і ліцензії складників — разом із програмою.
licenses="$app/Contents/Resources/Licenses"
cp LICENSE "$licenses/MU Stream — GPL-3.0.txt"
cp THIRD_PARTY.md "$licenses/"
cp Vendor/moonlight-common-c/LICENSE.txt "$licenses/moonlight-common-c.txt"
cp Vendor/moonlight-common-c/enet/LICENSE "$licenses/enet.txt"
cp Vendor/moonlight-common-c/nanors/LICENSE "$licenses/nanors.txt"
cp "$openssl/LICENSE.txt" "$licenses/OpenSSL.txt"
cp "$opus/COPYING" "$licenses/Opus.txt"

strip -x "$app/Contents/MacOS/MUStream"
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
[[ "$(lipo -archs "$app/Contents/MacOS/MUStream")" == arm64 ]] || { echo "Не arm64" >&2; exit 1; }
# Усе чуже має бути всередині: бібліотек Homebrew у залежностях бути не може.
if otool -L "$app/Contents/MacOS/MUStream" | tail -n +2 | grep -vE '^\s+(/usr/lib|/System)/'; then echo "Зайва залежність" >&2; exit 1; fi
"$app/Contents/MacOS/MUStream" --self-test
echo "Готово: $PWD/$app ($(du -sh "$app" | cut -f1 | tr -d ' '))"
