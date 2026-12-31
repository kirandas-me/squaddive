#!/bin/zsh
# Builds SquadDive.app from the SwiftPM package (no Xcode needed).
# Signing: uses $SQUADDIVE_SIGN_ID if set (a stable identity keeps macOS permissions across rebuilds), else ad-hoc.
# A Developer ID identity also turns on the hardened runtime, which notarization needs. SQUADDIVE_HARDENED=1 does that for any
# identity, to try it out.
set -euo pipefail
ROOT="${0:A:h}/.."
cd "$ROOT"
source "$ROOT/scripts/sdk.sh"
CONFIG="${1:-release}"
# The version people see. `make dmg` and `make release` read it from the built app.
VERSION="0.1.5"
# SQUADDIVE_DIST=1 builds the app other people download: nothing in it points at this folder or this Mac's user name.
DIST="${SQUADDIVE_DIST:-}"
BUILD=(-c "$CONFIG")
[[ -n "$DIST" ]] && BUILD+=(--scratch-path /private/tmp/squaddive-dist-build)
# The build number macOS compares: how many commits led here, so it rises with every change and is the same on every machine.
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
if [[ -n "$DIST" && "$(git rev-parse --is-shallow-repository 2>/dev/null)" != false ]]; then
  echo "error: a build other people download needs the whole git history for its build number (git fetch --unshallow)"; exit 1
fi

# A failed compile must stop here, or the previous binary would be packaged as if it were new.
set +e
swift build "${BUILD[@]}" 2>&1 | grep -vE "^\[[0-9]+/[0-9]+\] (Compiling|Write|Emitting|Linking)|^Building for"
[[ ${pipestatus[1]} -eq 0 ]] || { echo "build failed"; exit 1; }
set -e
BIN="$(swift build "${BUILD[@]}" --show-bin-path)/SquadDive"
[[ -x "$BIN" ]] || { echo "build failed"; exit 1; }

# SQUADDIVE_APP_OUT builds somewhere else, e.g. to test while the normal app is open.
APP="${SQUADDIVE_APP_OUT:-$ROOT/build/SquadDive.app}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/SquadDive"
# The helper Qwen3 speech recognition runs in, next to the app's own binary where it looks for it.
cp "${BIN:h}/squaddive-speech" "$APP/Contents/MacOS/squaddive-speech"
[[ -n "$DIST" ]] && strip -S -x "$APP/Contents/MacOS/SquadDive" "$APP/Contents/MacOS/squaddive-speech" 2>/dev/null
# Bundled web views (memory graph) and other resources.
[[ -d "$ROOT/Resources" ]] && cp -R "$ROOT/Resources/." "$APP/Contents/Resources/"
# License texts travel with the app.
for f in LICENSE THIRD_PARTY_NOTICES.md; do [[ -f "$ROOT/../$f" ]] && cp "$ROOT/../$f" "$APP/Contents/Resources/"; done

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>SquadDive</string>
  <key>CFBundleDisplayName</key><string>SquadDive</string>
  <key>CFBundleIdentifier</key><string>com.agentos.shell</string>
  <key>CFBundleExecutable</key><string>SquadDive</string>
  <key>CFBundleIconFile</key><string>SquadDive</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>__VERSION__</string>
  <key>CFBundleVersion</key><string>__BUILD_NUMBER__</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>SquadDiveProjectDir</key><string>__PROJECT_DIR__</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
  <key>NSLocalNetworkUsageDescription</key><string>SquadDive talks to a model server on your network when you add one in Settings.</string>
  <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>SquadDive</string><key>CFBundleURLSchemes</key><array><string>squaddive</string></array></dict></array>
  <key>NSAppleEventsUsageDescription</key><string>SquadDive controls apps on your behalf when you ask it to.</string>
  <key>NSMicrophoneUsageDescription</key><string>SquadDive listens while you hold the push-to-talk key, or for its wake word when you turn that on.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>SquadDive uses the town you are in when you choose “Use my location”, for things like the weather. It stays on this Mac.</string>
  <key>NSLocationUsageDescription</key><string>SquadDive uses the town you are in when you choose “Use my location”, for things like the weather. It stays on this Mac.</string>
  <key>NSCameraUsageDescription</key><string>SquadDive uses the camera only when something you asked for needs it.</string>
  <key>NSContactsUsageDescription</key><string>SquadDive shows names instead of numbers for your Messages conversations.</string>
  <key>NSScreenCaptureUsageDescription</key><string>SquadDive looks at the screen when an app can't be read directly.</string>
</dict></plist>
PLIST

# Prefer the stable local identity so macOS keeps Accessibility / Screen Recording / Keychain grants across rebuilds.
SQUADDIVE_SIGN_ID="${SQUADDIVE_SIGN_ID:-}"
if [[ -z "$SQUADDIVE_SIGN_ID" ]]; then
  # "SquadDive Local Dev" (docs/SETUP.md) first, else a local identity made before the rename.
  local_ids="$(security find-identity -p codesigning 2>/dev/null | grep -o '"[^"]* Local Dev"' | tr -d '"' || true)"
  if print -r -- "$local_ids" | grep -qx 'SquadDive Local Dev'; then SQUADDIVE_SIGN_ID="SquadDive Local Dev"
  else SQUADDIVE_SIGN_ID="${local_ids%%$'\n'*}"; fi
fi
# Let the app find the project's .env (API key) even when launched from Finder.
PROJECT_DIR="$(cd "$ROOT/.." && pwd)"
[[ -n "$DIST" ]] && PROJECT_DIR=""
/usr/bin/sed -i '' -e "s|__PROJECT_DIR__|$PROJECT_DIR|" -e "s|__VERSION__|$VERSION|" -e "s|__BUILD_NUMBER__|$BUILD_NUMBER|" "$APP/Contents/Info.plist"

SIGN_ID="${SQUADDIVE_SIGN_ID:--}"
# The helper first, with its own entitlements: only it may load the speech library it downloads, never the app.
SIGN=(--force --sign "$SIGN_ID" --identifier com.agentos.shell --entitlements "$ROOT/scripts/SquadDive.entitlements")
HELPER=(--force --sign "$SIGN_ID" --identifier com.agentos.shell.speech)
if [[ "$SIGN_ID" == "Developer ID Application:"* || -n "${SQUADDIVE_HARDENED:-}" ]]; then
  SIGN+=(--options runtime)
  HELPER+=(--options runtime --entitlements "$ROOT/scripts/SpeechHelper.entitlements")
  [[ "$SIGN_ID" == - ]] || { SIGN+=(--timestamp); HELPER+=(--timestamp); }
fi
codesign "${HELPER[@]}" "$APP/Contents/MacOS/squaddive-speech" >/dev/null
codesign "${SIGN[@]}" "$APP" >/dev/null
echo "Built $APP $VERSION ($BUILD_NUMBER) (signed: $SIGN_ID)"
