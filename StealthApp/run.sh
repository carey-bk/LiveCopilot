#!/bin/bash
# Native build + signed, stable per-user install. No API key is required to build.
set -euo pipefail
cd "$(dirname "$0")"
# Build outputs live in a .noindex folder so Spotlight and Launchpad do not list them as more
# copies of the app.
export LC_DERIVED_DATA="${LC_DERIVED_DATA:-build/DerivedData.noindex}"
./scripts/build.sh
BUILT="$LC_DERIVED_DATA/Build/Products/Release/LiveCopilot.app"
DEST="$HOME/Applications/LiveCopilot.app"
mkdir -p "$HOME/Applications"
# A stable identity keeps macOS privacy grants and the Keychain API key across reinstalls; an
# ad-hoc signature changes with every build. Choose one with LIVECOPILOT_SIGNING_IDENTITY or
# put its name or SHA-1 in the untracked .signing/identity. The bundle version is left alone.
SIGN_ID="${LIVECOPILOT_SIGNING_IDENTITY:-}"
if [[ -z "$SIGN_ID" && -s .signing/identity ]]; then SIGN_ID="$(head -n 1 .signing/identity | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"; fi
if [[ -z "$SIGN_ID" ]] && security find-identity -v -p codesigning 2>/dev/null | /usr/bin/grep -q 'LiveCopilot Local Signing'; then SIGN_ID='LiveCopilot Local Signing'; fi
if [[ -z "$SIGN_ID" ]]; then
  SIGN_ID='-'
  echo "Signing ad-hoc: permissions and the Keychain API key must be granted again after each install." >&2
fi
# Keep the installed build number while the version (e.g. 2.12) is unchanged; a new version gets
# a new, higher one. A fresh dated number stays above the public feed, so the updater does not
# offer the released build over a development install.
PLIST_BUDDY=/usr/libexec/PlistBuddy
NEW_VERSION="$($PLIST_BUDDY -c 'Print :CFBundleShortVersionString' "$BUILT/Contents/Info.plist")"
OLD_VERSION="$($PLIST_BUDDY -c 'Print :CFBundleShortVersionString' "$DEST/Contents/Info.plist" 2>/dev/null || true)"
OLD_BUILD="$($PLIST_BUDDY -c 'Print :CFBundleVersion' "$DEST/Contents/Info.plist" 2>/dev/null || true)"
if [[ "$NEW_VERSION" == "$OLD_VERSION" && "$OLD_BUILD" =~ ^[0-9]+(\.[0-9]+)*$ && "$OLD_BUILD" != "1" ]]; then BUILD="$OLD_BUILD"; else BUILD="$(date +%Y%m%d.%H%M%S)"; fi
$PLIST_BUDDY -c "Set :CFBundleVersion $BUILD" "$BUILT/Contents/Info.plist"
codesign --force --sign "$SIGN_ID" --entitlements Resources/LiveCopilot.entitlements "$BUILT"
codesign --verify --deep --strict "$BUILT"
if pgrep -x -u "$USER" LiveCopilot >/dev/null; then
    pkill -TERM -x -u "$USER" LiveCopilot
    for _ in {1..120}; do
      if ! pgrep -x -u "$USER" LiveCopilot >/dev/null; then break; fi
      sleep 0.1
    done
    if pgrep -x -u "$USER" LiveCopilot >/dev/null; then
      echo "LiveCopilot is still closing. Quit it and rerun to install safely." >&2; exit 1
    fi
fi
# Replace in place; no dated backup copies (each one showed up as another app in Launchpad).
rm -rf "$DEST.installing"
cp -R "$BUILT" "$DEST.installing"
rm -rf "$DEST"
mv "$DEST.installing" "$DEST"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [[ -x "$LSREGISTER" && -d "$BUILT" ]]; then "$LSREGISTER" -u "$BUILT" >/dev/null 2>&1 || true; fi
echo "Installed: $DEST"
open "$DEST" --args "$@"
