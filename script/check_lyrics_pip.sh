#!/usr/bin/env bash
set -euo pipefail
if [ "$#" -ne 1 ] && [[ "${PIP_PROBE_COMPILE_ONLY:-0}" != "1" ]]; then
  echo 'Usage: bash script/check_lyrics_pip.sh <booted simulator UUID>; or set PIP_PROBE_COMPILE_ONLY=1 and PIP_PROBE_OUTPUT_DIR' >&2
  exit 2
fi
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-lyrics-pip.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
if [[ "${PIP_PROBE_COMPILE_ONLY:-0}" == "1" ]]; then
  : "${PIP_PROBE_OUTPUT_DIR:?PIP_PROBE_OUTPUT_DIR is required in compile-only mode}"
  mkdir -p "$PIP_PROBE_OUTPUT_DIR"
fi
sdk_path="$(xcrun --sdk iphonesimulator --show-sdk-path)"
probe_arch="$(uname -m)"
mkdir -p "$repo_root/.build/ios-pip-qa"
xcrun --sdk iphonesimulator swiftc \
  -swift-version 6 -strict-concurrency=complete -default-isolation MainActor \
  -target "${probe_arch}-apple-ios26.5-simulator" -sdk "$sdk_path" \
  "$repo_root/Shared/LyricsActivityAttributes.swift" \
  "$repo_root/Miulu/Lyrics/LyricsModels.swift" \
  "$repo_root/Miulu/Lyrics/LiveLyricsSnapshot.swift" \
  "$repo_root/Miulu/Lyrics/LyricsPictureInPictureRenderer.swift" \
  "$repo_root/Miulu/Lyrics/LyricsPictureInPicturePlaybackCommands.swift" \
  "$repo_root/script/check_lyrics_pip.swift" \
  -o "$probe_dir/check-lyrics-pip"
if [[ "${PIP_PROBE_COMPILE_ONLY:-0}" == "1" ]]; then
  cp "$probe_dir/check-lyrics-pip" "$PIP_PROBE_OUTPUT_DIR/check-lyrics-pip"
  echo "Built PiP probe: $PIP_PROBE_OUTPUT_DIR/check-lyrics-pip"
  exit 0
fi
xcrun simctl spawn "$1" "$probe_dir/check-lyrics-pip" "$repo_root/.build/ios-pip-qa/lyric-frame.png"
