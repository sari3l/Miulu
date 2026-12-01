#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-qr-rendering.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
# Compile the production payload declaration without unrelated service clients.
printf 'import Foundation\n' > "$probe_dir/payload.swift"
sed -n '/^nonisolated enum MusicQRCodePayload/,/^}/p' \
  "$repo_root/Miulu/Services/MusicSourceService.swift" >> "$probe_dir/payload.swift"
xcrun swiftc -swift-version 6 -strict-concurrency=complete -default-isolation MainActor \
  -parse-as-library "$probe_dir/payload.swift" \
  "$repo_root/Miulu/Features/Accounts/QRCodeRenderer.swift" \
  "$repo_root/script/check_qr_rendering.swift" -o "$probe_dir/check"
"$probe_dir/check"
