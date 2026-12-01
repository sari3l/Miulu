#!/usr/bin/env bash
# Checks that login storage works in the ad-hoc community DMG: ad-hoc signed, sandboxed,
# hardened runtime, no keychain entitlement. Uses the real login keychain under a throwaway
# service name, so run it on a Mac (not in CI); it removes its keychain items afterwards.
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-adhoc-keychain.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT

bundle="$probe_dir/AdHocKeychainCheck.app"
mkdir -p "$bundle/Contents/MacOS"
xcrun swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
    "$project_root/Miulu/Accounts/KeychainSessionStore.swift" \
    "$project_root/script/check_adhoc_keychain.swift" -o "$bundle/Contents/MacOS/AdHocKeychainCheck"

# A sandboxed executable must live in an app bundle.
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.eonsen.miulu.adhoc-check</string>
<key>CFBundleExecutable</key><string>AdHocKeychainCheck</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST

# Same entitlements as the DMG: MacOS-AdHoc.entitlements plus the sandbox that
# ENABLE_APP_SANDBOX adds at build time.
cp "$project_root/Configuration/MacOS-AdHoc.entitlements" "$probe_dir/entitlements.plist"
/usr/libexec/PlistBuddy -c 'Add :com.apple.security.app-sandbox bool true' "$probe_dir/entitlements.plist"
codesign --force --sign - --options runtime --entitlements "$probe_dir/entitlements.plist" "$bundle"

"$bundle/Contents/MacOS/AdHocKeychainCheck"
