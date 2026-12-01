#!/bin/bash
set -euo pipefail
if [ "$#" -ne 1 ]; then
  echo 'Usage: bash script/check_ios_audio_events.sh <booted iOS 26.5+ simulator UUID>' >&2
  exit 2
fi
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d /tmp/miulu-ios-audio-events.XXXXXX)"
trap 'rm -rf "$probe_dir"' EXIT
sdk_path="$(xcrun --sdk iphonesimulator --show-sdk-path)"
probe_arch="$(uname -m)"
xcrun --sdk iphonesimulator swiftc \
  -swift-version 6 -strict-concurrency=complete -default-isolation MainActor \
  -target "${probe_arch}-apple-ios26.5-simulator" -sdk "$sdk_path" \
  "$repo_root/Miulu/Playback/IOSPlaybackAudioEvents.swift" \
  "$repo_root/script/check_ios_audio_events.swift" \
  -o "$probe_dir/check-ios-audio-events"
xcrun simctl spawn "$1" "$probe_dir/check-ios-audio-events"
