#!/bin/zsh
# Fast local arm64 build for NotchFlow.
# Usage: ./scripts/build-local.sh [--install]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
BUILD="$ROOT/build"
APP="$BUILD/NotchFlow.app"

SDK_FLAG=()
if [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]; then
  export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
  SDK_FLAG=(-sdk "$SDKROOT")
fi

echo "==> Preparing bundle"
rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> Building MediaRemote adapter helper"
ADAPTER="$ROOT/third_party/mediaremote-adapter"
if [ ! -f "$ADAPTER/CMakeLists.txt" ]; then
  git -C "$ROOT" submodule update --init --recursive
fi
STAGE_ADAPTER="$ROOT/assets/adapter"
mkdir -p "$STAGE_ADAPTER"
if [ ! -d "$ADAPTER/build/MediaRemoteAdapter.framework" ]; then
  ( cd "$ADAPTER" && mkdir -p build && cd build \
    && cmake .. -DCMAKE_BUILD_TYPE=Release > /dev/null \
    && cmake --build . > /dev/null )
fi
cp "$ADAPTER/bin/mediaremote-adapter.pl" "$STAGE_ADAPTER/"
cp -R "$ADAPTER/build/MediaRemoteAdapter.framework" "$STAGE_ADAPTER/"
cp "$ADAPTER/build/MediaRemoteAdapterTestClient" "$STAGE_ADAPTER/"

echo "==> Compiling Swift ($(uname -m))"
swiftc -O -swift-version 5 -module-name NotchFlow \
  -target "$(uname -m)-apple-macosx14.0" \
  "${SDK_FLAG[@]}" \
  -o "$APP/Contents/MacOS/NotchFlow" "$ROOT"/src/*.swift
strip -STx "$APP/Contents/MacOS/NotchFlow"

echo "==> Generating app icon"
ICONSET="$BUILD/AppIcon.iconset"
mkdir -p "$ICONSET"
for spec in 16:icon_16x16 32:icon_16x16@2x 32:icon_32x32 64:icon_32x32@2x 128:icon_128x128 256:icon_128x128@2x 256:icon_256x256 512:icon_256x256@2x 512:icon_512x512 1024:icon_512x512@2x; do
  sips -z ${spec%%:*} ${spec%%:*} "$ROOT/assets/AppIcon.png" --out "$ICONSET/${spec##*:}.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

echo "==> Writing Info.plist & bundling adapter"
cp "$ROOT/assets/Info.plist" "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"
cp "$STAGE_ADAPTER/mediaremote-adapter.pl" "$APP/Contents/Resources/"
cp -R "$STAGE_ADAPTER/MediaRemoteAdapter.framework" "$APP/Contents/Resources/"
cp "$STAGE_ADAPTER/MediaRemoteAdapterTestClient" "$APP/Contents/Resources/"
cp "$ADAPTER/LICENSE" "$APP/Contents/Resources/MediaRemoteAdapter-LICENSE"
cp "$ROOT/third_party/skylight-reference/LICENSE" "$APP/Contents/Resources/SkyLightWindow-LICENSE"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE"

echo "==> Code signing"
SIGN_ID="${NOTCHFLOW_SIGN_IDENTITY:-}"
if [[ -z "$SIGN_ID" ]] && security find-identity -p codesigning 2>/dev/null | grep -q "NotchFlow Self-Signed"; then
  SIGN_ID="NotchFlow Self-Signed"
fi
if [[ -n "$SIGN_ID" ]]; then
  for target in "$APP/Contents/Resources/MediaRemoteAdapter.framework" "$APP/Contents/Resources/MediaRemoteAdapterTestClient" "$APP"; do
    codesign --force --sign "$SIGN_ID" --timestamp=none "$target"
  done
else
  for target in "$APP/Contents/Resources/MediaRemoteAdapter.framework" "$APP/Contents/Resources/MediaRemoteAdapterTestClient" "$APP"; do
    codesign --force --sign - --timestamp=none "$target"
  done
fi
codesign -v --deep "$APP"

if [[ "${1:-}" == "--install" ]]; then
  echo "==> Installing to /Applications/NotchFlow.app"
  rm -rf /Applications/NotchFlow.app
  cp -R "$APP" /Applications/NotchFlow.app
fi

echo "==> Built: $APP"
