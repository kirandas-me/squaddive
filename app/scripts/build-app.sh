#!/bin/zsh
# Builds Friday.app from the SwiftPM package (no Xcode needed).
# Signing: uses $FRIDAY_SIGN_ID if set (a stable identity keeps macOS permissions across rebuilds), else ad-hoc.
set -euo pipefail
ROOT="${0:A:h}/.."
cd "$ROOT"
CONFIG="${1:-release}"
# The version people see. `make dmg` and `make release` read it from the built app.
VERSION="0.1.0"
# FRIDAY_DIST=1 builds the app other people download: nothing in it points at this folder or this Mac's user name.
DIST="${FRIDAY_DIST:-}"
BUILD=(-c "$CONFIG")
[[ -n "$DIST" ]] && BUILD+=(--scratch-path /private/tmp/friday-dist-build)

# A failed compile must stop here, or the previous binary would be packaged as if it were new.
set +e
swift build "${BUILD[@]}" 2>&1 | grep -vE "^\[[0-9]+/[0-9]+\] (Compiling|Write|Emitting|Linking)|^Building for"
[[ ${pipestatus[1]} -eq 0 ]] || { echo "build failed"; exit 1; }
set -e
BIN="$(swift build "${BUILD[@]}" --show-bin-path)/Friday"
[[ -x "$BIN" ]] || { echo "build failed"; exit 1; }

# FRIDAY_APP_OUT builds somewhere else, e.g. to test while the normal app is open.
APP="${FRIDAY_APP_OUT:-$ROOT/build/Friday.app}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Friday"
[[ -n "$DIST" ]] && strip -S -x "$APP/Contents/MacOS/Friday" 2>/dev/null
# Bundled web views (memory graph) and other resources.
[[ -d "$ROOT/Resources" ]] && cp -R "$ROOT/Resources/." "$APP/Contents/Resources/"
# License texts travel with the app.
for f in LICENSE THIRD_PARTY_NOTICES.md; do [[ -f "$ROOT/../$f" ]] && cp "$ROOT/../$f" "$APP/Contents/Resources/"; done

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Friday</string>
  <key>CFBundleDisplayName</key><string>Friday</string>
  <key>CFBundleIdentifier</key><string>com.agentos.shell</string>
  <key>CFBundleExecutable</key><string>Friday</string>
  <key>CFBundleIconFile</key><string>Friday</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>__VERSION__</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>FridayProjectDir</key><string>__PROJECT_DIR__</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>Friday</string><key>CFBundleURLSchemes</key><array><string>friday</string></array></dict></array>
  <key>NSAppleEventsUsageDescription</key><string>Friday controls apps on your behalf when you ask it to.</string>
  <key>NSMicrophoneUsageDescription</key><string>Friday listens while you hold the push-to-talk key, or for its wake word when you turn that on.</string>
  <key>NSCameraUsageDescription</key><string>Friday uses the camera only when something you asked for needs it.</string>
  <key>NSContactsUsageDescription</key><string>Friday shows names instead of numbers for your Messages conversations.</string>
  <key>NSScreenCaptureUsageDescription</key><string>Friday looks at the screen when an app can't be read directly.</string>
</dict></plist>
PLIST

# Prefer the stable local identity so macOS keeps Accessibility / Screen Recording / Keychain grants across rebuilds.
if [[ -z "${FRIDAY_SIGN_ID:-}" ]] && security find-identity -p codesigning 2>/dev/null | grep -q '"Friday Local Dev"'; then
  FRIDAY_SIGN_ID="Friday Local Dev"
fi
# Let the app find the project's .env (API key) even when launched from Finder.
PROJECT_DIR="$(cd "$ROOT/.." && pwd)"
[[ -n "$DIST" ]] && PROJECT_DIR=""
/usr/bin/sed -i '' -e "s|__PROJECT_DIR__|$PROJECT_DIR|" -e "s|__VERSION__|$VERSION|" "$APP/Contents/Info.plist"

SIGN_ID="${FRIDAY_SIGN_ID:--}"
codesign --force --deep --sign "$SIGN_ID" --identifier com.agentos.shell "$APP" >/dev/null
echo "Built $APP (signed: $SIGN_ID)"
