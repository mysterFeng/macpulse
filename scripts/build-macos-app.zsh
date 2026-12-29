#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

HOST_ARCH="$(arch -arm64 uname -m 2>/dev/null || uname -m)"
if [[ "$HOST_ARCH" == "arm64" ]]; then
  CLANG_ARCH="arm64"
  SWIFT_TARGET="arm64-apple-macosx14.0"
else
  CLANG_ARCH="x86_64"
  SWIFT_TARGET="x86_64-apple-macosx14.0"
fi

APP_BUNDLE="$ROOT_DIR/bin/MacPulse.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

BUILD_TMP="$(mktemp -d /tmp/macpulse-build.XXXXXX)"
trap 'rm -rf "$BUILD_TMP"' EXIT

SWIFT_CACHE="${SWIFT_CACHE_DIR:-/tmp/macpulse-swiftcache}"
mkdir -p "$SWIFT_CACHE" "$MACOS_DIR" "$RES_DIR"
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR"

# 1. Compile C sensor bridge (AppleSMC + IOHID fallback)
clang -O2 -Wall -Wextra -arch "$CLANG_ARCH" -mmacosx-version-min=14.0 \
  -c "$ROOT_DIR/Sources/CSensors/MacPulseSensors.c" \
  -o "$BUILD_TMP/MacPulseSensors.o"

# 2. Compile native Swift + SwiftUI MenuBarExtra app
SWIFT_SOURCES=(
  "$ROOT_DIR/Sources/Models/PulseModels.swift"
  "$ROOT_DIR/Sources/Core/SystemMetricsCollector.swift"
  "$ROOT_DIR/Sources/Core/ProcessScanner.swift"
  "$ROOT_DIR/Sources/Core/SafetyPolicy.swift"
  "$ROOT_DIR/Sources/Core/ProcessCleaner.swift"
  "$ROOT_DIR/Sources/Core/LaunchAgentManager.swift"
  "$ROOT_DIR/Sources/State/PulseStore.swift"
  "$ROOT_DIR/Sources/UI/MenuBarLabelView.swift"
  "$ROOT_DIR/Sources/UI/ThermalDiskBarView.swift"
  "$ROOT_DIR/Sources/UI/AnomalyCardView.swift"
  "$ROOT_DIR/Sources/UI/ProcessListView.swift"
  "$ROOT_DIR/Sources/UI/DashboardPopoverView.swift"
  "$ROOT_DIR/Sources/App/MacPulseApp.swift"
)

swiftc -O -target "$SWIFT_TARGET" \
  -module-cache-path "$SWIFT_CACHE" \
  -import-objc-header "$ROOT_DIR/Sources/CSensors/MacPulseSensors.h" \
  "${SWIFT_SOURCES[@]}" \
  "$BUILD_TMP/MacPulseSensors.o" \
  -framework SwiftUI -framework AppKit -framework IOKit -framework CoreFoundation -framework UserNotifications \
  -o "$MACOS_DIR/MacPulse"

# 3. Generate native vector AppIcon.icns
swiftc -O -target "$SWIFT_TARGET" -module-cache-path "$SWIFT_CACHE" \
  -framework AppKit -framework CoreGraphics \
  "$ROOT_DIR/scripts/make_icon.swift" -o "$BUILD_TMP/make_icon"
"$BUILD_TMP/make_icon" "$RES_DIR/AppIcon.icns"

# 4. Write Info.plist (LSUIElement=true keeps app strictly in menu bar)
cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleDisplayName</key><string>MacPulse</string>
  <key>CFBundleExecutable</key><string>MacPulse</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>local.macpulse.app</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>MacPulse</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict>
</plist>
PLIST

# 5. Sign app bundle & verify strictly
chmod +x "$ROOT_DIR/scripts/codesign-local.zsh"
"$ROOT_DIR/scripts/codesign-local.zsh" "$APP_BUNDLE" local.macpulse.app
codesign --verify --deep --strict "$APP_BUNDLE"

echo "✅ Built native MacPulse.app: $APP_BUNDLE ($HOST_ARCH)"
