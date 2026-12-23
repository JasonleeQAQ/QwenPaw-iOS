#!/bin/zsh
# 编译并在已启动的模拟器中重新打开 App。用法：Tools/run.sh [App 启动参数]
cd "${0:A:h}/.." || exit 1
Tools/build.sh build || exit 1
xcrun simctl install booted build/Build/Products/Debug-iphonesimulator/QwenPaw.app &&
xcrun simctl launch --terminate-running-process booted local.jason.qwenpaw "$@"
