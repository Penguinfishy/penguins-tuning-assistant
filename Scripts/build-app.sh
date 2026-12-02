#!/bin/bash
# Builds "Penguins Tuning Assistant.app" (Apple Silicon, arm64) into ./build.
#   Scripts/build-app.sh            -> build/Penguins Tuning Assistant.app
#   Scripts/build-app.sh --pkg      -> also build/PenguinsTuningAssistant.pkg (installs to /Applications)
#   Scripts/build-app.sh --zip      -> also build/PenguinsTuningAssistant-macOS-arm64.zip (prebuilt backup for GitHub Releases)
# Needs Xcode or just the Command Line Tools (xcode-select --install). No other dependencies.
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Penguins Tuning Assistant"
EXE="PenguinsTuningAssistant"
BUNDLE_ID="io.github.penguins-tuning-assistant"
VERSION="$(grep -m1 'static let version' Sources/TuningCore/AppInfo.swift | sed -E 's/.*"(.*)".*/\1/')"

echo "▸ Compiling (release, arm64)…"
swift build -c release --arch arm64 --product "$EXE"
BIN="$(swift build -c release --arch arm64 --show-bin-path)/$EXE"

APP="build/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$EXE"

# App icon: the artwork in Resources/AppIcon.iconset; falls back to the drawn icon if that folder is missing.
ICONSET="Resources/AppIcon.iconset"
if [[ ! -d "$ICONSET" ]]; then
  echo "▸ Drawing the app icon…"
  ICONSET="build/AppIcon.iconset"
  rm -rf "$ICONSET"
  "$APP/Contents/MacOS/$EXE" --render-icon "$ICONSET"
fi
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"

# Written only by "Create to Install.command" so the first launch can tidy up the build source.
if [[ -n "${PTA_BUILD_ORIGIN:-}" ]]; then
  printf '%s' "$PTA_BUILD_ORIGIN" > "$APP/Contents/Resources/build-origin.json"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key><string>$EXE</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>GPLv3. Source: github.com/Penguinfishy/penguins-tuning-assistant</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Penguins Tuning Assistant listens to your measurement mics through your audio interface to measure your speakers.</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Only used when you approve sending settings to your DSP on your own network.</string>
</dict>
</plist>
PLIST

# Ad-hoc signature (no Apple account needed). Locally built apps carry no quarantine flag, so they open normally.
xattr -cr "$APP"
codesign --force --deep --sign - "$APP"
echo "✓ Built: $APP"

for arg in "$@"; do
  case "$arg" in
    --pkg)
      pkgbuild --component "$APP" --install-location /Applications --identifier "$BUNDLE_ID" --version "$VERSION" "build/PenguinsTuningAssistant.pkg"
      echo "✓ Built: build/PenguinsTuningAssistant.pkg"
      ;;
    --zip)
      (cd build && ditto -c -k --keepParent "$APP_NAME.app" "PenguinsTuningAssistant-$VERSION-macOS-arm64.zip")
      echo "✓ Built: build/PenguinsTuningAssistant-$VERSION-macOS-arm64.zip"
      ;;
  esac
done
