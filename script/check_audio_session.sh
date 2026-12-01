#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-audio-session.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
    "$project_root/Miulu/Playback/PlaybackAudioSession.swift" \
    "$project_root/Miulu/Playback/PlaybackStartGate.swift" \
    "$project_root/script/check_audio_session.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
