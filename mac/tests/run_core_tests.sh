#!/bin/bash
# Biên dịch DubCore + tests/CoreTests.swift rồi chạy kiểm tra.
set -euo pipefail
cd "$(dirname "$0")/.."
./build_app.sh >/dev/null   # tạo build-support/overlay.yaml nếu máy cần
FLAGS=()
[ -f build-support/overlay.yaml ] && FLAGS=(-vfsoverlay build-support/overlay.yaml -Xcc -ivfsoverlay -Xcc build-support/overlay.yaml)
mkdir -p build
swiftc -parse-as-library -module-name DubTests -target "$(uname -m)-apple-macosx14.0" ${FLAGS[@]+"${FLAGS[@]}"} \
  Sources/DubCore/*.swift tests/CoreTests.swift -o build/core-tests 2>&1 | grep -E "error" || true
build/core-tests
