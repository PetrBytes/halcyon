#!/usr/bin/env bash
# Builds a universal (arm64 + x86_64) Release build with SwiftPM, assembles
# Halcyon.app, ad-hoc signs it, and packages .zip + .dmg into ./dist.
#
# Env vars:
#   VERSION   version for Info.plist and file names (default: latest git tag or 0.0.0-dev)
#   ARCHS     architectures to build (default: "arm64 x86_64"; CI uses arm64 alone on work branches)
#   SKIP_DMG  set to 1 to skip the .dmg (faster local builds)
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"

APP_NAME="Halcyon"
BUNDLE_ID="com.petrbytes.halcyon"
HELPER_NAME="halcyon-helper"
MIN_MACOS="14.0"

VERSION="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null || echo 0.0.0-dev)}"
VERSION="${VERSION#v}"
# CFBundleShortVersionString must be numeric (x.y.z); strip any -suffix.
SHORT_VERSION="${VERSION%%-*}"
BUILD_NUMBER="${GITHUB_RUN_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"

BUILD_DIR="$ROOT/build"
DIST_DIR="$ROOT/dist"
rm -rf "$BUILD_DIR" "$DIST_DIR"
mkdir -p "$BUILD_DIR" "$DIST_DIR"
# Keep build copies out of Spotlight so only the installed app shows up.
touch "$BUILD_DIR/.metadata_never_index" "$DIST_DIR/.metadata_never_index"

ARCHS="${ARCHS:-arm64 x86_64}"
echo "==> Building $APP_NAME $VERSION (build $BUILD_NUMBER) for: $ARCHS"
# -Osize: this app is I/O-bound, so smaller code beats the last bit of speed.
SWIFT_FLAGS=(-c release -Xswiftc -Osize)
for arch in $ARCHS; do SWIFT_FLAGS+=(--arch "$arch"); done
swift build "${SWIFT_FLAGS[@]}"
BIN_DIR="$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)"

for exe in "$APP_NAME" "$HELPER_NAME"; do
  [[ -f "$BIN_DIR/$exe" ]] || { echo "error: $BIN_DIR/$exe not found" >&2; exit 1; }
  lipo -info "$BIN_DIR/$exe"
done

echo "==> Assembling $APP_NAME.app"
APP="$BUILD_DIR/$APP_NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp "$BIN_DIR/$HELPER_NAME" "$APP/Contents/Resources/$HELPER_NAME"

# Helper launchd plist + install/uninstall scripts
if [[ -d Resources/helper ]]; then
  cp -R Resources/helper/. "$APP/Contents/Resources/"
  chmod +x "$APP/Contents/Resources/"*.sh 2>/dev/null || true
else
  echo "warning: Resources/helper/ not found; helper install files not bundled" >&2
fi

# SwiftPM resource bundles (if any target declares resources)
find "$BIN_DIR" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$APP/Contents/Resources/" \;

# App icon, if one is added later
ICON_KEY=""
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  ICON_KEY="<key>CFBundleIconFile</key><string>AppIcon</string>"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>Halcyon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$SHORT_VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
  <key>NSAppleEventsUsageDescription</key><string>Halcyon uses this to show what's playing in Spotify, control playback, and count unread mail in its widgets.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Halcyon shows your recent and in-progress downloads in its widgets.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Halcyon shows your next events in its Calendar widget. They stay on your Mac.</string>
  <key>NSCalendarsUsageDescription</key><string>Halcyon shows your next events in its Calendar widget. They stay on your Mac.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Halcyon connects to Halcyon Link on your Windows PC to show its stats and control its volume. The connection is end-to-end encrypted.</string>
  <key>NSBonjourServices</key><array><string>_halcyonlink._tcp</string></array>
  <key>NSAudioCaptureUsageDescription</key><string>Halcyon changes each app's volume by passing its sound through the mixer. Nothing is recorded or saved.</string>
  $ICON_KEY
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> Stripping debug symbols"
# The unstripped copy names Halcyon's own frames in call graphs (scripts/ci-perf.sh). It stays
# in build/, outside the app and the downloads.
cp "$APP/Contents/MacOS/$APP_NAME" "$BUILD_DIR/$APP_NAME.unstripped"
strip -x "$APP/Contents/MacOS/$APP_NAME" "$APP/Contents/Resources/$HELPER_NAME" 2>/dev/null

echo "==> Ad-hoc signing"
# Sign the nested helper first, then the bundle.
codesign --force --sign - --timestamp=none "$APP/Contents/Resources/$HELPER_NAME"
codesign --force --deep --sign - --timestamp=none "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "==> Packaging"
ZIP="$DIST_DIR/$APP_NAME-$VERSION.zip"
DMG="$DIST_DIR/$APP_NAME-$VERSION.dmg"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

if [[ "${SKIP_DMG:-0}" != "1" ]]; then
  STAGE="$BUILD_DIR/dmg"
  mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "Halcyon" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
fi

(cd "$DIST_DIR" && shasum -a 256 *.zip *.dmg 2>/dev/null > SHA256SUMS.txt)
echo "==> Done"; ls -lh "$DIST_DIR"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  { echo "app_name=$APP_NAME"; echo "version=$VERSION"; } >> "$GITHUB_OUTPUT"
fi
