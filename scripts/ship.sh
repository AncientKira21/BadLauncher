#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="$ROOT_DIR/build/DerivedData"
DIST_DIR="$ROOT_DIR/build/dist"
OUT_APP="$ROOT_DIR/build/BadLauncher.app"

FORMAT="both"
CONFIG="Release"
SKIP_BUILD="0"
UPDATE_CASK="0"

for arg in "$@"; do
  case "$arg" in
    dmg|pkg|both)
      FORMAT="$arg"
      ;;
    --debug)
      CONFIG="Debug"
      ;;
    --release)
      CONFIG="Release"
      ;;
    --skip-build)
      SKIP_BUILD="1"
      ;;
    --update-cask)
      UPDATE_CASK="1"
      ;;
    -h|--help)
      echo "Usage: ./scripts/ship.sh [dmg|pkg|both] [--release|--debug] [--skip-build] [--update-cask]"
      exit 0
      ;;
    *)
      echo "Unknown argument: $arg" >&2
      echo "Usage: ./scripts/ship.sh [dmg|pkg|both] [--release|--debug] [--skip-build]" >&2
      exit 1
      ;;
  esac
done

STAGE="$(mktemp -d /tmp/badlauncher_ship.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT

APP_SIGN_ID="$(security find-identity -v -p codesigning | grep -v "REVOKED" | grep "Developer ID Application:" | head -n 1 | awk '{print $2}' || true)"
if [ -z "$APP_SIGN_ID" ]; then
  APP_SIGN_ID="$(security find-identity -v -p codesigning | grep -v "REVOKED" | grep "Apple Development:" | head -n 1 | awk '{print $2}' || true)"
fi
if [ -z "$APP_SIGN_ID" ]; then
  echo "Error: No valid Developer ID Application or Apple Development signing identity found in Keychain." >&2
  exit 1
fi

INSTALLER_SIGN_ID="$(security find-identity -v | grep -v "REVOKED" | grep "Developer ID Installer:" | head -n 1 | awk '{print $2}' || true)"

if [ "$SKIP_BUILD" = "0" ]; then
  echo "==> Building BadLauncher ($CONFIG)..."
  xcodebuild \
    -project "$ROOT_DIR/BadLauncher.xcodeproj" \
    -scheme BadLauncher \
    -configuration "$CONFIG" \
    -derivedDataPath "$DERIVED" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    DEVELOPMENT_TEAM="" \
    build

  BUILT_APP="$DERIVED/Build/Products/$CONFIG/BadLauncher.app"
  ditto --norsrc "$BUILT_APP" "$STAGE/BadLauncher.app"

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
  codesign --force --deep --options runtime --sign "$APP_SIGN_ID" "$STAGE/BadLauncher.app"
  codesign --verify --deep --strict "$STAGE/BadLauncher.app"

  rm -rf "$OUT_APP"
  ditto "$STAGE/BadLauncher.app" "$OUT_APP"
else
  if [ ! -d "$OUT_APP" ]; then
    echo "Error: $OUT_APP not found. Run without --skip-build first." >&2
    exit 1
  fi
  ditto --norsrc "$OUT_APP" "$STAGE/BadLauncher.app"
  xattr -cr "$STAGE/BadLauncher.app"
fi

STAGED_APP="$STAGE/BadLauncher.app"
VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$STAGED_APP/Contents/Info.plist" || echo "1.0.0")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$STAGED_APP/Contents/Info.plist" || echo "com.ancientkira.badlauncher")"

mkdir -p "$DIST_DIR"

if [ "$FORMAT" = "dmg" ] || [ "$FORMAT" = "both" ]; then
  echo "==> Packaging DMG..."
  DMG_ROOT="$STAGE/dmg_root"
  mkdir -p "$DMG_ROOT"
  ditto "$STAGED_APP" "$DMG_ROOT/BadLauncher.app"
  ln -s /Applications "$DMG_ROOT/Applications"

  TMP_DMG="$STAGE/BadLauncher-${VERSION}.dmg"
  OUT_DMG="$DIST_DIR/BadLauncher-${VERSION}.dmg"
  rm -f "$TMP_DMG" "$OUT_DMG"

  hdiutil create \
    -volname "BadLauncher" \
    -srcfolder "$DMG_ROOT" \
    -ov \
    -format UDZO \
    "$TMP_DMG"

  codesign --force --sign "$APP_SIGN_ID" "$TMP_DMG"
  cp "$TMP_DMG" "$OUT_DMG"
  DMG_SHA256="$(shasum -a 256 "$OUT_DMG" | awk '{print $1}')"
  echo "DMG ready: $OUT_DMG (sha256: $DMG_SHA256)"
fi

# Also package .zip for the built-in SwiftUpdater auto-updater
echo "==> Packaging ZIP (for auto-updater)..."
OUT_ZIP="$DIST_DIR/BadLauncher-${VERSION}.zip"
rm -f "$OUT_ZIP"
ditto -c -k --sequesterRsrc --keepParent "$STAGED_APP" "$OUT_ZIP"
echo "ZIP ready: $OUT_ZIP"

if [ "$FORMAT" = "pkg" ] || [ "$FORMAT" = "both" ]; then
  echo "==> Packaging PKG..."
  PKG_ROOT="$STAGE/pkg_root"
  mkdir -p "$PKG_ROOT/Applications"
  ditto "$STAGED_APP" "$PKG_ROOT/Applications/BadLauncher.app"

  COMP_PKG="$STAGE/BadLauncher-component.pkg"
  TMP_PKG="$STAGE/BadLauncher-${VERSION}.pkg"
  OUT_PKG="$DIST_DIR/BadLauncher-${VERSION}.pkg"
  rm -f "$COMP_PKG" "$TMP_PKG" "$OUT_PKG"

  pkgbuild \
    --root "$PKG_ROOT" \
    --identifier "$BUNDLE_ID" \
    --version "$VERSION" \
    --install-location "/" \
    "$COMP_PKG"

  if [ -n "$INSTALLER_SIGN_ID" ]; then
    productbuild \
      --package "$COMP_PKG" \
      --sign "$INSTALLER_SIGN_ID" \
      "$TMP_PKG"
  else
    productbuild \
      --package "$COMP_PKG" \
      "$TMP_PKG"
  fi

  cp "$TMP_PKG" "$OUT_PKG"
  PKG_SHA256="$(shasum -a 256 "$OUT_PKG" | awk '{print $1}')"
  echo "PKG ready: $OUT_PKG (sha256: $PKG_SHA256)"

  CASK_FILE="$ROOT_DIR/Casks/badlauncher.rb"
  if [ "$UPDATE_CASK" = "1" ] && [ -f "$CASK_FILE" ]; then
    /usr/bin/sed -i '' -E "s/^  version \".*\"/  version \"${VERSION}\"/" "$CASK_FILE"
    /usr/bin/sed -i '' -E "s/^  sha256 .*/  sha256 \"${PKG_SHA256}\"/" "$CASK_FILE"
    echo "Updated Homebrew cask (PKG): $CASK_FILE"
  fi
fi

echo "==> Done! Shipping artifacts in: $DIST_DIR"
