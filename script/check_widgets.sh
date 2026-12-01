#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d /tmp/miulu-widget-checks.XXXXXX)"
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -swift-version 6 -strict-concurrency=complete -default-isolation MainActor \
  "$repo_root/Shared/MiuluWidgetSnapshot.swift" \
  "$repo_root/Miulu/Widgets/MiuluWidgetSnapshotWriter.swift" \
  "$repo_root/Miulu/Widgets/MiuluWidgetLyricExcerpt.swift" \
  "$repo_root/Miulu/Widgets/MiuluWidgetLyricPlayback.swift" \
  "$repo_root/Miulu/Lyrics/LyricsModels.swift" \
  "$repo_root/script/check_widgets.swift" -o "$probe_dir/check-widgets"
"$probe_dir/check-widgets"
