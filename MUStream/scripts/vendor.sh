#!/bin/bash
# Оновлює Vendor/moonlight-common-c до заданого коміту разом із його enet і nanors. Далі — поправити Vendor/UPSTREAM.md.
#   vendor.sh <коміт>    — замінити
#   vendor.sh --check    — лише порівняти з комітом, записаним у Vendor/UPSTREAM.md
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
dest="$root/Vendor/moonlight-common-c"
commit="${1:?коміт moonlight-common-c або --check}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
check=""
if [[ "$commit" == --check ]]; then
    check=1
    commit="$(grep -oE '[0-9a-f]{40}' "$root/Vendor/UPSTREAM.md" | head -1)"
fi
git clone -q https://github.com/moonlight-stream/moonlight-common-c "$tmp/c"
git -C "$tmp/c" checkout -q "$commit"
git -C "$tmp/c" submodule update -q --init
new="$tmp/new"; mkdir -p "$new/enet" "$new/nanors/deps"
cp -R "$tmp/c/src" "$tmp/c/LICENSE.txt" "$tmp/c/README.md" "$tmp/c/CMakeLists.txt" "$new/"
cp "$tmp"/c/enet/*.c "$tmp/c/enet/LICENSE" "$tmp/c/enet/README" "$new/enet/"; cp -R "$tmp/c/enet/include" "$new/enet/"
cp "$tmp"/c/nanors/rs.{c,h} "$tmp/c/nanors/LICENSE" "$tmp/c/nanors/README.md" "$new/nanors/"
cp -R "$tmp/c/nanors/deps/obl" "$new/nanors/deps/"
git -C "$tmp/c" submodule status
if [[ -n "$check" ]]; then
    diff -r "$new" "$dest"
    echo "Vendor збігається з upstream: $(find "$dest" -type f | wc -l | tr -d ' ') файлів"
else
    rm -rf "$dest"
    cp -R "$new" "$dest"
fi
