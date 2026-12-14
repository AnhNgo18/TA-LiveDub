#!/bin/bash
# Vẽ Resources/AppIcon.png bằng tools/make_icon.swift rồi tạo Resources/AppIcon.icns.
set -euo pipefail
cd "$(dirname "$0")/.."
OV=()
[ -f build-support/overlay.yaml ] && OV=(-vfsoverlay build-support/overlay.yaml -Xcc -ivfsoverlay -Xcc build-support/overlay.yaml)
mkdir -p build
swiftc ${OV[@]+"${OV[@]}"} -o build/make_icon tools/make_icon.swift
build/make_icon Resources/AppIcon.png
SET=build/AppIcon.iconset
rm -rf "$SET"; mkdir -p "$SET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out "$SET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/AppIcon.png --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o Resources/AppIcon.icns
echo "✓ Resources/AppIcon.icns"
# Biểu tượng extension Chrome (cắt bỏ lề trong suốt quanh ô vuông).
sips -c 832 832 Resources/AppIcon.png --out build/ext-icon.png >/dev/null
for s in 16 32 48 128; do sips -z $s $s build/ext-icon.png --out "extension/icons/icon$s.png" >/dev/null; done
echo "✓ extension/icons"
