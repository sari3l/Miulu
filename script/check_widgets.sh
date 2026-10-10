#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d /tmp/elk-widget-checks.XXXXXX)"
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -swift-version 6 -strict-concurrency=complete -default-isolation MainActor \
  "$repo_root/Shared/ElkWidgetSnapshot.swift" \
  "$repo_root/elk/Widgets/ElkWidgetSnapshotWriter.swift" \
  "$repo_root/elk/Widgets/ElkWidgetLyricExcerpt.swift" \
  "$repo_root/elk/Widgets/ElkWidgetLyricPlayback.swift" \
  "$repo_root/elk/Lyrics/LyricsModels.swift" \
  "$repo_root/script/check_widgets.swift" -o "$probe_dir/check-widgets"
"$probe_dir/check-widgets"
