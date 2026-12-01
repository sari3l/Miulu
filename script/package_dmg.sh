#!/usr/bin/env bash
# Build Miulu for macOS and package it as a DMG in dist/.
#
#   ./script/package_dmg.sh            Sign with the project's team (Signing.local.xcconfig),
#                                      or APP_SIGN_IDENTITY; NOTARY_PROFILE notarizes.
#   ./script/package_dmg.sh --adhoc    Ad-hoc signed community build. Needs no developer
#                                      account; users clear quarantine with xattr once.
#
# MIULU_VERSION overrides the marketing version (CI passes the release tag).
set -euo pipefail

APP_NAME="Miulu"
SCHEME="Miulu"
MODE="team"
if [[ "${1:-}" == "--adhoc" ]]; then
  MODE="adhoc"
elif [[ -n "${1:-}" ]]; then
  echo "usage: $0 [--adhoc]" >&2
  exit 2
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_PATH="$ROOT_DIR/Miulu.xcodeproj"
DERIVED_DATA="$ROOT_DIR/.build/dmg-derived-data-$MODE"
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

if [[ -n "${MIULU_VERSION:-}" ]]; then
  BUILD_ARGUMENTS+=("MARKETING_VERSION=$MIULU_VERSION")
fi

if [[ "$MODE" == "adhoc" ]]; then
  # Ad-hoc identity and entitlements without restricted keys; see the xcconfig.
  BUILD_ARGUMENTS+=(-xcconfig "$ROOT_DIR/Configuration/AdHoc.xcconfig")
elif [[ -n "${APP_SIGN_IDENTITY:-}" ]]; then
  BUILD_ARGUMENTS+=(
    CODE_SIGN_STYLE=Manual
    "CODE_SIGN_IDENTITY=$APP_SIGN_IDENTITY"
  )
fi

rm -rf "$APP_BUNDLE"
xcodebuild "${BUILD_ARGUMENTS[@]}" build

codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

SIGNATURE_DETAILS="$(codesign -dvv "$APP_BUNDLE" 2>&1)"
APP_AUTHORITY="$(sed -n 's/^Authority=//p' <<<"$SIGNATURE_DETAILS" | sed -n '1p')"

if [[ "$MODE" == "adhoc" ]]; then
  if ! grep -q '^Signature=adhoc' <<<"$SIGNATURE_DETAILS"; then
    echo "Expected an ad-hoc signature." >&2
    exit 1
  fi
  # An ad-hoc app that claims restricted entitlements is killed at launch.
  if codesign -d --entitlements - --xml "$APP_BUNDLE" 2>/dev/null \
      | grep -qE 'keychain-access-groups|associated-domains|application-identifier|icloud'; then
    echo "The ad-hoc app must not claim restricted entitlements." >&2
    exit 1
  fi
fi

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

if [[ "$MODE" == "adhoc" ]]; then
  cat > "$STAGING_DIR/安装说明.txt" <<'NOTE'
安装 Miulu

1. 把 Miulu 拖到「应用程序」文件夹。
2. 打开「终端」，运行下面这行命令（只需一次，更新后再运行一次）：

   xattr -dr com.apple.quarantine /Applications/Miulu.app

3. 打开 Miulu。

为什么需要这一步：这个版本没有经过 Apple 公证，macOS 会提示「已损坏」或
「无法验证开发者」。上面的命令只移除下载时附加的隔离标记，不会改动 App 本身。
也可以先尝试打开一次，再到「系统设置 → 隐私与安全性」点「仍要打开」。

这个版本的登录信息只保存在本机钥匙串，不通过 iCloud 同步；
miulu.eonsen.app 分享链接不会直接打开 App。
源码与问题反馈：https://github.com/sari3l/Miulu
NOTE
fi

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
if [[ "$MODE" == "adhoc" ]]; then
  echo "Ad-hoc community build: users run 'xattr -dr com.apple.quarantine /Applications/Miulu.app' once."
else
  echo "App signing authority: ${APP_AUTHORITY:-none}"
  if [[ "$APP_AUTHORITY" != "Developer ID Application:"* ]]; then
    echo "Warning: this is a local-development DMG, not a notarized public release." >&2
  fi
fi
echo "Created $DMG_PATH"
