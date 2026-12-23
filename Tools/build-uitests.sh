#!/bin/zsh
cd "${0:A:h}/.." || exit 1
xcodegen generate -q && xcodebuild build-for-testing -project QwenPaw.xcodeproj -scheme QwenPawUITests \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build ARCHS=arm64 2>&1 | grep -E "error:|BUILD" | sort -u
