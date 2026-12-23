#!/bin/zsh
# 生成工程并编译（模拟器，Debug）。用法：Tools/build.sh [额外的 xcodebuild 参数]
set -o pipefail
cd "${0:A:h}/.." || exit 1
xcodegen generate -q || exit 1
xcodebuild -project QwenPaw.xcodeproj -scheme QwenPaw -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build ARCHS=arm64 "${@:-build}" 2>&1 | grep -E "error:|warning: |BUILD|error " | sort -u | head -40
