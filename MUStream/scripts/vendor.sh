#!/bin/bash
# Оновлює Vendor/moonlight-common-c до заданого коміту разом із його enet і nanors. Далі — поправити Vendor/UPSTREAM.md.
set -euo pipefail
commit="${1:?коміт moonlight-common-c}"
root="$(cd "$(dirname "$0")/.." && pwd)"
dest="$root/Vendor/moonlight-common-c"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
git clone -q https://github.com/moonlight-stream/moonlight-common-c "$tmp/c"
git -C "$tmp/c" checkout -q "$commit"
git -C "$tmp/c" submodule update -q --init
rm -rf "$dest"; mkdir -p "$dest/enet" "$dest/nanors/deps"
cp -R "$tmp/c/src" "$tmp/c/LICENSE.txt" "$tmp/c/README.md" "$tmp/c/CMakeLists.txt" "$dest/"
cp "$tmp"/c/enet/*.c "$tmp/c/enet/LICENSE" "$tmp/c/enet/README" "$dest/enet/"; cp -R "$tmp/c/enet/include" "$dest/enet/"
cp "$tmp"/c/nanors/rs.{c,h} "$tmp/c/nanors/LICENSE" "$tmp/c/nanors/README.md" "$dest/nanors/"
cp -R "$tmp/c/nanors/deps/obl" "$dest/nanors/deps/"
git -C "$tmp/c" submodule status
