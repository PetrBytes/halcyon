#!/usr/bin/env bash
# Builds a universal (arm64 + x86_64) Release build with SwiftPM, assembles
# Halcyon.app, signs it (see "Signing" below), and packages .zip + .dmg into ./dist.
#
# Env vars:
#   VERSION   version for Info.plist and file names (default: latest git tag or 0.0.0-dev)
#   ARCHS     architectures to build (default: "arm64 x86_64"; CI uses arm64 alone on work branches)
#   SKIP_DMG  set to 1 to skip the .dmg (faster local builds)
#   SIGN_IDENTITY, MACOS_SIGNING_P12, SIGN_THROWAWAY, REQUIRE_SIGNING: see "Signing" below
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

echo "==> Signing"
# macOS keeps privacy permissions (Accessibility, Full Disk Access, Screen Recording, audio
# capture, Automation) for the app's designated requirement. With an ad-hoc signature that is
# the hash of one build, so every update asked for them again. Signed with the same
# certificate, every build has the same requirement and keeps them. See
# scripts/make-signing-cert.sh. Where the certificate comes from, first match wins:
#   SIGN_IDENTITY        a code signing identity already in your keychain (name or SHA-1)
#   MACOS_SIGNING_P12    the base64 .p12 (the repository secret in CI), password
#                        MACOS_SIGNING_P12_PASSWORD (default "halcyon")
#   SIGN_THROWAWAY=1     a new certificate for this build only (CI without the secret, so the
#                        signing steps are still tested; it keeps no permissions)
#   otherwise            ad-hoc, as before
# REQUIRE_SIGNING=1 (release builds) fails instead of falling back.
IDENTITY="${SIGN_IDENTITY:-}"
KEYCHAIN_ARGS=()
SIGN_KEYCHAIN=""
OLD_KEYCHAINS=()
cleanup_keychain() {
  [[ -n "$SIGN_KEYCHAIN" ]] || return 0
  if (( ${#OLD_KEYCHAINS[@]} )); then security list-keychains -d user -s "${OLD_KEYCHAINS[@]}" 2>/dev/null || true; fi
  security delete-keychain "$SIGN_KEYCHAIN" 2>/dev/null || true
}
trap cleanup_keychain EXIT

P12_B64="${MACOS_SIGNING_P12:-}"
P12_PASS="${MACOS_SIGNING_P12_PASSWORD:-halcyon}"
CERT_KIND="the given identity"
if [[ -z "$IDENTITY" && -z "$P12_B64" && "${SIGN_THROWAWAY:-0}" == "1" ]]; then
  echo "warning: no signing certificate given; signing with a throwaway one (permissions won't carry over)" >&2
  bash "$ROOT/scripts/make-signing-cert.sh" "$BUILD_DIR/throwaway-cert" >/dev/null
  P12_B64="$(cat "$BUILD_DIR/throwaway-cert/halcyon-signing.p12.base64")"
  P12_PASS="halcyon"
  CERT_KIND="a throwaway certificate"
elif [[ -n "$P12_B64" ]]; then
  CERT_KIND="the Halcyon certificate"
fi

if [[ -z "$IDENTITY" && -n "$P12_B64" ]]; then
  # A keychain of its own for this build, deleted on exit.
  SIGN_KEYCHAIN="$BUILD_DIR/signing.keychain-db"
  KC_PASS="$(openssl rand -hex 16)"
  P12="$BUILD_DIR/signing.p12"
  printf '%s' "$P12_B64" | base64 --decode > "$P12"
  security create-keychain -p "$KC_PASS" "$SIGN_KEYCHAIN"
  security set-keychain-settings -lut 3600 "$SIGN_KEYCHAIN"
  security unlock-keychain -p "$KC_PASS" "$SIGN_KEYCHAIN"
  security import "$P12" -k "$SIGN_KEYCHAIN" -P "$P12_PASS" -T /usr/bin/codesign >/dev/null
  # Let codesign use the key without a keychain prompt.
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PASS" "$SIGN_KEYCHAIN" >/dev/null
  # codesign looks for the certificate in the search list too.
  while IFS= read -r kc; do OLD_KEYCHAINS+=("$kc"); done < <(security list-keychains -d user | sed -e 's/^ *"//' -e 's/" *$//')
  security list-keychains -d user -s "$SIGN_KEYCHAIN" ${OLD_KEYCHAINS[@]+"${OLD_KEYCHAINS[@]}"}
  rm -f "$P12"
  # Sign by SHA-1, so it works whether or not the self-signed certificate is trusted.
  IDENTITY="$(security find-identity -p codesigning "$SIGN_KEYCHAIN" | awk '/^ *1\)/ {print $2; exit}')"
  [[ -n "$IDENTITY" ]] || { echo "error: the signing certificate holds no code signing identity" >&2; exit 1; }
  KEYCHAIN_ARGS=(--keychain "$SIGN_KEYCHAIN")
fi

if [[ -z "$IDENTITY" ]]; then
  if [[ "${REQUIRE_SIGNING:-0}" == "1" ]]; then
    echo "error: REQUIRE_SIGNING=1 but no certificate: add the MACOS_SIGNING_P12 secret (see docs/SIGNING.md)" >&2
    exit 1
  fi
  echo "warning: ad-hoc signing; macOS will ask for permissions again after installing this build" >&2
  IDENTITY="-"
  CERT_KIND="ad-hoc"
fi
echo "Signing with $CERT_KIND ($IDENTITY)"

# The nested helper first (its own identifier), then the bundle.
codesign --force --timestamp=none --sign "$IDENTITY" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} \
  --identifier "$BUNDLE_ID.helper" "$APP/Contents/Resources/$HELPER_NAME"
codesign --force --timestamp=none --sign "$IDENTITY" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
# The requirement macOS keeps permissions for. With the Halcyon certificate it must read
#   identifier "com.petrbytes.halcyon" and certificate leaf = H"<same hash every build>"
echo "Designated requirement:"
codesign --display --requirements - "$APP" 2>&1 | sed -n 's/^designated => /  /p'
codesign --display --verbose=2 "$APP" 2>&1 | grep -E "^(Identifier|Authority|Signature)=" || true
# The Halcyon certificate must never change silently: a new one makes every user grant the
# permissions again. EXPECTED_CERT_SHA1 (set in CI) is its SHA-1.
if [[ "$CERT_KIND" == "the Halcyon certificate" && -n "${EXPECTED_CERT_SHA1:-}" ]]; then
  if [[ "$(echo "$IDENTITY" | tr 'A-F' 'a-f')" != "$(echo "$EXPECTED_CERT_SHA1" | tr 'A-F' 'a-f')" ]]; then
    echo "error: MACOS_SIGNING_P12 holds certificate $IDENTITY, not the Halcyon one ($EXPECTED_CERT_SHA1)" >&2
    exit 1
  fi
  echo "Certificate matches the Halcyon one"
fi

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
