#!/bin/sh
# Значки MU Station из SVG (нужен rsvg-convert): icon.ico 16–256 px, icon.png 256 px (окна), значки трея 16 и 32 px
# для светлой и тёмной панели задач. 16–32 px — упрощённый рисунок (station-small.svg), крупнее — полный (station.svg).
set -e
cd "$(dirname "$0")"
T=$(mktemp -d)
for s in 16 24 32; do rsvg-convert -w $s -h $s station-small.svg -o "$T/$s.png"; done
for s in 48 64 256; do rsvg-convert -w $s -h $s station.svg -o "$T/$s.png"; done
node pack-ico.cjs icon.ico "$T/16.png" "$T/24.png" "$T/32.png" "$T/48.png" "$T/64.png" "$T/256.png"
cp "$T/256.png" icon.png
for v in dark light; do
  rsvg-convert -w 16 -h 16 "tray-$v.svg" -o "tray-$v.png"
  rsvg-convert -w 32 -h 32 "tray-$v.svg" -o "tray-$v@2x.png"
done
rm -rf "$T"
