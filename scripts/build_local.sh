#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="$ROOT_DIR/build/DerivedData"
APP_PATH="$DERIVED/Build/Products/Debug/BadLauncher.app"
OUT_APP="$ROOT_DIR/build/BadLauncher.app"
XCENT="$DERIVED/Build/Intermediates.noindex/BadLauncher.build/Debug/BadLauncher.build/BadLauncher.app.xcent"

xcodebuild \
  -project "$ROOT_DIR/BadLauncher.xcodeproj" \
  -scheme BadLauncher \
  -configuration Debug \
  -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  DEVELOPMENT_TEAM="" \
  build

SIGN_ID="$(security find-identity -v -p codesigning | grep -v "REVOKED" | grep "Apple Development:" | head -n 1 | awk '{print $2}')"
if [ -z "$SIGN_ID" ]; then
  echo "Error: No valid Apple Development signing identity found in Keychain." >&2
  exit 1
fi

STAGE="$(mktemp -d /tmp/badlauncher_sign.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT
ditto --norsrc "$APP_PATH" "$STAGE/BadLauncher.app"
if [ -d "$ROOT_DIR/BadLauncher/LaunchpadAppIcon.icon" ]; then
  ICON_TMP="$STAGE/launchpad_icon_out"
  mkdir -p "$ICON_TMP"
  xcrun actool "$ROOT_DIR/BadLauncher/LaunchpadAppIcon.icon" \
    --compile "$ICON_TMP" \
    --app-icon LaunchpadAppIcon \
    --minimum-deployment-target 26.0 \
    --platform macosx \
    --output-partial-info-plist "$ICON_TMP/partial.plist" >/dev/null || true
  if [ -f "$ICON_TMP/LaunchpadAppIcon.icns" ]; then
    cp "$ICON_TMP/LaunchpadAppIcon.icns" "$STAGE/BadLauncher.app/Contents/Resources/LaunchpadAppIcon.icns"
  fi
fi
if [ -d "$ROOT_DIR/BadLauncher/LaunchpadMacOS27Icon.icon" ]; then
  ICON27_TMP="$STAGE/launchpad27_icon_out"
  mkdir -p "$ICON27_TMP"
  xcrun actool "$ROOT_DIR/BadLauncher/LaunchpadMacOS27Icon.icon" \
    --compile "$ICON27_TMP" \
    --app-icon LaunchpadMacOS27Icon \
    --minimum-deployment-target 26.0 \
    --platform macosx \
    --output-partial-info-plist "$ICON27_TMP/partial.plist" >/dev/null || true
  if [ -f "$ICON27_TMP/LaunchpadMacOS27Icon.icns" ]; then
    cp "$ICON27_TMP/LaunchpadMacOS27Icon.icns" "$STAGE/BadLauncher.app/Contents/Resources/LaunchpadMacOS27Icon.icns"
  fi
fi
xattr -cr "$STAGE/BadLauncher.app"
codesign --force --deep --sign "$SIGN_ID" "$STAGE/BadLauncher.app"
codesign --verify --deep --strict "$STAGE/BadLauncher.app"

rm -rf "$OUT_APP"
ditto "$STAGE/BadLauncher.app" "$OUT_APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$OUT_APP"
touch "$OUT_APP"

echo "Built & signed ($SIGN_ID): $OUT_APP"
