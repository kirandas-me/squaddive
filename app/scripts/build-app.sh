#!/bin/zsh
# Builds Friday.app from the SwiftPM package (no Xcode needed).
# Signing: uses $FRIDAY_SIGN_ID if set (a stable identity keeps macOS permissions across rebuilds), else ad-hoc.
set -euo pipefail
ROOT="${0:A:h}/.."
cd "$ROOT"
CONFIG="${1:-release}"

swift build -c "$CONFIG" 2>&1 | grep -vE "^\[[0-9]+/[0-9]+\] (Compiling|Write|Emitting|Linking)|^Building for" || true
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Friday"
[[ -x "$BIN" ]] || { echo "build failed"; exit 1; }

APP="$ROOT/build/Friday.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Friday"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Friday</string>
  <key>CFBundleDisplayName</key><string>Friday</string>
  <key>CFBundleIdentifier</key><string>com.agentos.shell</string>
  <key>CFBundleExecutable</key><string>Friday</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>FridayProjectDir</key><string>__PROJECT_DIR__</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>Friday</string><key>CFBundleURLSchemes</key><array><string>friday</string></array></dict></array>
  <key>NSAppleEventsUsageDescription</key><string>Friday controls apps on your behalf when you ask it to.</string>
  <key>NSMicrophoneUsageDescription</key><string>Friday listens while you hold the push-to-talk key, or for its wake word when you turn that on.</string>
  <key>NSCameraUsageDescription</key><string>Friday looks through the camera only when you or an agent asks who's in front of it (face recognition stays on your Mac).</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Friday recognises its wake word (“Hey Friday”) on your Mac.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Friday reads and adds calendar events when you ask (meetings, prep, trips).</string>
  <key>NSCalendarsUsageDescription</key><string>Friday reads and adds calendar events when you ask.</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>Friday reads and adds reminders when you ask.</string>
  <key>NSRemindersUsageDescription</key><string>Friday reads and adds reminders when you ask.</string>
  <key>NSContactsUsageDescription</key><string>Friday looks people up in your contacts when you ask (phone, email, birthday).</string>
  <key>NSScreenCaptureUsageDescription</key><string>Friday looks at the screen when an app can't be read directly.</string>
</dict></plist>
PLIST

# Prefer the stable local identity so macOS keeps Accessibility / Screen Recording / Keychain grants across rebuilds.
if [[ -z "${FRIDAY_SIGN_ID:-}" ]] && security find-identity -p codesigning 2>/dev/null | grep -q '"Friday Local Dev"'; then
  FRIDAY_SIGN_ID="Friday Local Dev"
fi
# Let the app find the project's .env (API key) even when launched from Finder.
PROJECT_DIR="$(cd "$ROOT/.." && pwd)"
/usr/bin/sed -i '' "s|__PROJECT_DIR__|$PROJECT_DIR|" "$APP/Contents/Info.plist"

SIGN_ID="${FRIDAY_SIGN_ID:--}"
codesign --force --deep --sign "$SIGN_ID" --identifier com.agentos.shell "$APP" >/dev/null
echo "Built $APP (signed: $SIGN_ID)"
