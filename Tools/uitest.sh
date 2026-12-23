#!/bin/zsh
# 端到端测试，需先运行 Tools/mock_server.py --cut 5。用法：Tools/uitest.sh <截图目录> [用例名…]
cd "${0:A:h}/.." || exit 1
shots=$1; shift; mkdir -p "$shots"
only=(); for t in "$@"; do only+=("-only-testing:QwenPawUITests/FlowTests/$t"); done
TEST_RUNNER_SHOT_DIR="$shots" xcodebuild test-without-building -project QwenPaw.xcodeproj -scheme QwenPawUITests \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' -derivedDataPath build -parallel-testing-enabled NO -collect-test-diagnostics never \
  ARCHS=arm64 $only 2>&1 | grep -E "error:|Test [Cc]ase.*(passed|failed)|TEST" | sort -u | cut -c1-260
