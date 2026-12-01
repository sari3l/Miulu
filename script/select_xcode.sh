#!/usr/bin/env bash
# CI helper: switch to the newest installed Xcode (stable first, then betas) and
# fail early when it is older than 27, whose SDKs Miulu builds against.
set -euo pipefail

pick() { ls -d /Applications/Xcode_*.app 2>/dev/null | grep -E "$1" | sort -V | tail -1 || true; }
xcode="$(pick '^/Applications/Xcode_[0-9.]+\.app$')"
major() { "$1/Contents/Developer/usr/bin/xcodebuild" -version 2>/dev/null | awk 'NR==1 {split($2, v, "."); print v[1]}'; }
if [[ -z "$xcode" || "$(major "$xcode")" -lt 27 ]]; then
  beta="$(pick 'beta')"
  [[ -n "$beta" ]] && xcode="$beta"
fi
if [[ -n "$xcode" ]]; then
  sudo xcode-select -s "$xcode"
fi
xcodebuild -version
if [[ "$(xcodebuild -version | awk 'NR==1 {split($2, v, "."); print v[1]}')" -lt 27 ]]; then
  echo "::error::Miulu needs Xcode 27 or later (iOS 27 / macOS 27 SDK); found $(xcodebuild -version | head -1)."
  exit 1
fi
