#!/usr/bin/env bash
set -euo pipefail

APP_NAME="PrivateRadioWidget"
BUNDLE_ID="com.private-radio.widget"
MIN_SYSTEM_VERSION="13.0"
APP_VERSION="0.1.0"

INSTALL=0
VERIFY=0
RELEASE=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --install)
      INSTALL=1
      ;;
    --verify)
      VERIFY=1
      ;;
    --release)
      RELEASE=1
      ;;
    --version)
      shift
      if [ "$#" -eq 0 ]; then
        echo "error: --version requires a value" >&2
        exit 2
      fi
      APP_VERSION="$1"
      ;;
    -h|--help)
      echo "usage: $0 [--install] [--verify] [--release] [--version <ver>]" >&2
      exit 0
      ;;
    *)
      echo "usage: $0 [--install] [--verify] [--release] [--version <ver>]" >&2
      exit 2
      ;;
  esac
  shift
done

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
PACKAGE_DIR="$ROOT_DIR/desktop/macos"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_MACOS="$APP_CONTENTS/MacOS"
APP_RESOURCES="$APP_CONTENTS/Resources"
APP_BINARY="$APP_MACOS/$APP_NAME"
RESOURCE_ROOT="$APP_RESOURCES/PrivateRadioRoot"
INFO_PLIST="$APP_CONTENTS/Info.plist"
ICON_SOURCE="$ROOT_DIR/desktop/macos/Resources/AppIcon.icns"

pkill -f "$APP_BUNDLE/Contents/MacOS/$APP_NAME" >/dev/null 2>&1 || true
pkill -f "$APP_BUNDLE/Contents/MacOS/private-radio-core" >/dev/null 2>&1 || true
pkill -f "$APP_BUNDLE/Contents/MacOS/private-radio-agent" >/dev/null 2>&1 || true
if [ "$INSTALL" -eq 1 ]; then
  pkill -f "/Applications/$APP_NAME.app/Contents/MacOS/$APP_NAME" >/dev/null 2>&1 || true
  pkill -f "/Applications/$APP_NAME.app/Contents/MacOS/private-radio-core" >/dev/null 2>&1 || true
  pkill -f "/Applications/$APP_NAME.app/Contents/MacOS/private-radio-agent" >/dev/null 2>&1 || true
fi

GO_BUILD_ENV=()
if [ -z "${DEVELOPER_DIR:-}" ] && [ -z "${SDKROOT:-}" ]; then
  if [ -x "/Library/Developer/CommandLineTools/usr/bin/clang" ] && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk" ]; then
    GO_BUILD_ENV+=("DEVELOPER_DIR=/Library/Developer/CommandLineTools")
  elif command -v xcrun >/dev/null 2>&1; then
    RESOLVED_SDKROOT="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
    if [ -n "$RESOLVED_SDKROOT" ]; then
      GO_BUILD_ENV+=("SDKROOT=$RESOLVED_SDKROOT")
    fi
  fi
fi

# macOS 27+ dyld requires LC_UUID on all Mach-O executables; force external linking so Apple ld emits LC_UUID.
GO_LDFLAGS="-linkmode=external"

SWIFT_BUILD_ARGS=(--package-path "$PACKAGE_DIR" -c release)
if ! swift build "${SWIFT_BUILD_ARGS[@]}"; then
  SWIFT_BUILD_ARGS+=(--build-system native)
  swift build "${SWIFT_BUILD_ARGS[@]}"
fi
SWIFT_BUILD_DIR="$(swift build "${SWIFT_BUILD_ARGS[@]}" --show-bin-path)"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_MACOS" "$RESOURCE_ROOT"

cp "$SWIFT_BUILD_DIR/$APP_NAME" "$APP_BINARY"
chmod +x "$APP_BINARY"
if [ -f "$ICON_SOURCE" ]; then
  cp "$ICON_SOURCE" "$APP_RESOURCES/AppIcon.icns"
fi

run_go_build() {
  if [ "${#GO_BUILD_ENV[@]}" -gt 0 ]; then
    env "${GO_BUILD_ENV[@]}" go build -ldflags="$GO_LDFLAGS" "$@"
  else
    go build -ldflags="$GO_LDFLAGS" "$@"
  fi
}

run_go_build -o "$APP_MACOS/private-radio-core" ./cmd/core
run_go_build -o "$APP_MACOS/private-radio-agent" ./cmd/agent
chmod +x "$APP_MACOS/private-radio-core" "$APP_MACOS/private-radio-agent"

if command -v otool >/dev/null 2>&1; then
  for bin in "$APP_BINARY" "$APP_MACOS/private-radio-core" "$APP_MACOS/private-radio-agent"; do
    if ! otool -l "$bin" | grep -q "LC_UUID"; then
      echo "error: missing LC_UUID load command in $bin" >&2
      exit 1
    fi
  done
fi

copy_dir() {
  local source="$1"
  local target="$2"
  mkdir -p "$target"
  if [ -d "$source" ]; then
    /usr/bin/ditto "$source" "$target"
  fi
}

if [ "$RELEASE" -eq 1 ]; then
  mkdir -p "$RESOURCE_ROOT/input" "$RESOURCE_ROOT/snapshot" "$RESOURCE_ROOT/lyrics-cache"
  if [ -f "$ROOT_DIR/input/music-library.example.xml" ]; then
    cp "$ROOT_DIR/input/music-library.example.xml" "$RESOURCE_ROOT/input/music-library.example.xml"
  fi
  if [ -f "$ROOT_DIR/snapshot/.gitkeep" ]; then
    cp "$ROOT_DIR/snapshot/.gitkeep" "$RESOURCE_ROOT/snapshot/.gitkeep"
  fi
else
  copy_dir "$ROOT_DIR/input" "$RESOURCE_ROOT/input"
  copy_dir "$ROOT_DIR/snapshot" "$RESOURCE_ROOT/snapshot"
  copy_dir "$ROOT_DIR/lyrics-cache" "$RESOURCE_ROOT/lyrics-cache"
fi

cat >"$INFO_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>$APP_NAME</string>
  <key>CFBundleIdentifier</key>
  <string>$BUNDLE_ID</string>
  <key>CFBundleName</key>
  <string>$APP_NAME</string>
  <key>CFBundleShortVersionString</key>
  <string>$APP_VERSION</string>
  <key>CFBundleVersion</key>
  <string>$APP_VERSION</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>LSMinimumSystemVersion</key>
  <string>$MIN_SYSTEM_VERSION</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSBluetoothAlwaysUsageDescription</key>
  <string>用于连接并控制 Sony WH-1000XM4 耳机。</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>用于读取和控制本地 Apple Music 播放状态及前台应用上下文。</string>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key>
    <true/>
  </dict>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
PLIST

if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
fi

if [ "$INSTALL" -eq 1 ]; then
  INSTALL_BUNDLE="/Applications/$APP_NAME.app"
  rm -rf "$INSTALL_BUNDLE"
  /usr/bin/ditto "$APP_BUNDLE" "$INSTALL_BUNDLE"
fi

TARGET_BUNDLE="$APP_BUNDLE"
if [ "$INSTALL" -eq 1 ]; then
  TARGET_BUNDLE="/Applications/$APP_NAME.app"
fi

if [ "$VERIFY" -eq 1 ]; then
  /usr/bin/open -n "$TARGET_BUNDLE"
  for _ in {1..40}; do
    if pgrep -f "$TARGET_BUNDLE/Contents/MacOS/$APP_NAME" >/dev/null; then
      break
    fi
    sleep 0.25
  done
  for url in "http://127.0.0.1:8080/v1/health" "http://127.0.0.1:8787/v1/local/health"; do
    for _ in {1..120}; do
      if curl -fsS "$url" >/dev/null 2>&1; then
        break
      fi
      sleep 0.25
    done
    curl -fsS "$url" >/dev/null
  done
fi

echo "$TARGET_BUNDLE"
