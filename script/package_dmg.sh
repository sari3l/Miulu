#!/usr/bin/env bash
set -euo pipefail

APP_NAME="Miulu"
SCHEME="Miulu"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_PATH="$ROOT_DIR/Miulu.xcodeproj"
DERIVED_DATA="$ROOT_DIR/.build/dmg-derived-data"
APP_BUNDLE="$DERIVED_DATA/Build/Products/Release/$APP_NAME.app"
DIST_DIR="$ROOT_DIR/dist"
STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/miulu-dmg.XXXXXX")"

cleanup() {
  rm -rf "$STAGING_DIR"
}
trap cleanup EXIT

BUILD_ARGUMENTS=(
  -project "$PROJECT_PATH"
  -scheme "$SCHEME"
  -configuration Release
  -sdk macosx
  -destination "generic/platform=macOS"
  -derivedDataPath "$DERIVED_DATA"
)

if [[ -n "${APP_SIGN_IDENTITY:-}" ]]; then
  BUILD_ARGUMENTS+=(
    CODE_SIGN_STYLE=Manual
    "CODE_SIGN_IDENTITY=$APP_SIGN_IDENTITY"
  )
fi

xcodebuild "${BUILD_ARGUMENTS[@]}" build

codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

SIGNATURE_DETAILS="$(codesign -dvv "$APP_BUNDLE" 2>&1)"
APP_AUTHORITY="$(sed -n 's/^Authority=//p' <<<"$SIGNATURE_DETAILS" | sed -n '1p')"

if [[ -n "${NOTARY_PROFILE:-}" && "$APP_AUTHORITY" != "Developer ID Application:"* ]]; then
  echo "Notarization requires the app to be signed with Developer ID Application." >&2
  echo "Current authority: ${APP_AUTHORITY:-none}" >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist")"
DMG_PATH="$DIST_DIR/$APP_NAME-$VERSION.dmg"

mkdir -p "$DIST_DIR"
ditto "$APP_BUNDLE" "$STAGING_DIR/$APP_NAME.app"
ln -s /Applications "$STAGING_DIR/Applications"

rm -f "$DMG_PATH"
hdiutil create \
  -volname "$APP_NAME $VERSION" \
  -srcfolder "$STAGING_DIR" \
  -format UDZO \
  -ov \
  "$DMG_PATH"

DMG_IDENTITY="${DMG_SIGN_IDENTITY:-}"
if [[ -z "$DMG_IDENTITY" && "$APP_AUTHORITY" == "Developer ID Application:"* ]]; then
  DMG_IDENTITY="$APP_AUTHORITY"
fi

if [[ -n "$DMG_IDENTITY" ]]; then
  codesign --force --timestamp --sign "$DMG_IDENTITY" "$DMG_PATH"
fi

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  if [[ "$DMG_IDENTITY" != "Developer ID Application:"* ]]; then
    echo "Notarization requires the DMG to be signed with Developer ID Application." >&2
    exit 1
  fi

  xcrun notarytool submit "$DMG_PATH" \
    --keychain-profile "$NOTARY_PROFILE" \
    --wait
  xcrun stapler staple "$DMG_PATH"
  xcrun stapler validate "$DMG_PATH"
  spctl --assess --type execute --verbose=4 "$APP_BUNDLE"
  spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG_PATH"
fi

hdiutil verify "$DMG_PATH"
echo "App signing authority: ${APP_AUTHORITY:-none}"
if [[ "$APP_AUTHORITY" != "Developer ID Application:"* ]]; then
  echo "Warning: this is a local-development DMG, not a notarized public release." >&2
fi
echo "Created $DMG_PATH"
