#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-playback-intent.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
baseline_sources=(-D MIULU_PLAYBACK_INTENT_TEST)
if [[ -n "${PLAYBACK_BASELINE_CARPLAY_FILE:-}" ]]; then
    baseline_sources+=(-D MIULU_CARPLAY_PRESENTATION_BASELINE "$PLAYBACK_BASELINE_CARPLAY_FILE")
fi
xcrun swiftc "${baseline_sources[@]}" -Onone -g -parse-as-library -swift-version 6 -strict-concurrency=complete -default-isolation MainActor \
    "$project_root/Miulu/Models/MusicModels.swift" \
    "$project_root/Miulu/Models/MusicDisplayText.swift" \
    "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/Miulu/Services/MusicSourceService.swift" \
    "$project_root/Miulu/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/Miulu/Library/UnifiedRecordingStore.swift" \
    "$project_root/Miulu/Library/LibraryBrowseLifecycle.swift" \
    "$project_root/Miulu/Library/LibraryPersistence.swift" \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Library/LibraryReadStore.swift" \
    "$project_root/Miulu/Library/LibraryReceiptHydrator.swift" \
    "$project_root/Miulu/Library/LibraryCommitTicket.swift" \
    "$project_root/Miulu/Library/LibraryWriteHooks.swift" \
    "$project_root/Miulu/Library/BackgroundLibraryWriter.swift" \
    "$project_root/Miulu/Library/AccountPlaylistImporter.swift" \
    "$project_root/Miulu/Library/RecentPlaybackHistory.swift" \
    "$project_root/Miulu/Library/LocalEntityStore.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine.swift" \
    "$project_root/Miulu/Library/LibraryWriteReceipt.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine+Legacy.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine+Aliases.swift" \
    "$project_root/Miulu/Library/BackgroundLibraryWriteError.swift" \
    "$project_root/Miulu/Data/CatalogSearchImporter.swift" \
    "$project_root/Miulu/Services/Unlock/PyncmdClient.swift" \
    "$project_root/Miulu/Services/Unlock/YouTubeUnlockProvider.swift" \
    "$project_root/Miulu/Playback/UnblockService.swift" \
    "$project_root/Miulu/Playback/PlaybackResolutionPlan.swift" \
    "$project_root/Miulu/Playback/PlaybackEngine.swift" \
    "$project_root/Miulu/Playback/AVPlayerPlaybackEngine.swift" \
    "$project_root/Miulu/Playback/PlaybackDispatcher.swift" \
    "$project_root/Miulu/Playback/PlaybackAudition.swift" \
    "$project_root/Miulu/Playback/MusicKitPlaybackEngine.swift" \
    "$project_root/Miulu/Services/AppleMusic/AppleMusicAccessError.swift" \
    "$project_root/Miulu/Playback/UnlockFailurePlaybackPolicy.swift" \
    "$project_root/Miulu/Playback/LocalAutoplayRanking.swift" \
    "$project_root/Miulu/Lyrics/LyricsModels.swift" \
    "$project_root/Miulu/Sharing/LyricsShareSelection.swift" \
    "${PLAYBACK_CONTROLLER_SOURCE:-$project_root/Miulu/Playback/PlayerController.swift}" \
    "$project_root/Miulu/Services/MusicExperimentStore.swift" \
    "$project_root/script/check_playback_intent.swift" \
    "$project_root/script/check_playback_modes.swift" \
    "$project_root/script/check_playback_failure.swift" \
    "$project_root/script/check_playback_audition.swift" \
    "$project_root/script/check_native_playback.swift" -o "$probe_dir/probe"
"$probe_dir/probe" "$@"
