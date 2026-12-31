#!/bin/zsh
# Compiles NotchFlow's models and views with each test entry point and runs it.
set -eu
cd "$(dirname "$0")/.."
SDK_FLAG=()
if [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]; then
  export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
  SDK_FLAG=(-sdk "$SDKROOT")
fi
TEST_DIR=$(mktemp -d /tmp/notchflow-tests.XXXXXX)
trap 'rm -rf "$TEST_DIR"' EXIT
SOURCES=($(ls src/*.swift | grep -v '/main.swift$'))
TARGETS=(${@:-NotchFlowTests ActivitiesTests RecentTests SpacesTests GlassTests})
for t in $TARGETS; do
  mkdir -p "$TEST_DIR/$t"
  cp "tests/$t.swift" "$TEST_DIR/$t/main.swift"
  echo "==> $t"
  swiftc -O -swift-version 5 -module-name NotchFlow -target "$(uname -m)-apple-macosx14.0" "${SDK_FLAG[@]}" \
    $SOURCES "$TEST_DIR/$t/main.swift" -o "$TEST_DIR/$t/run"
  "$TEST_DIR/$t/run"
done
