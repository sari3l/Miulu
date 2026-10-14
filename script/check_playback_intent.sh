#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-playback-intent.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
baseline_sources=(-D ELK_PLAYBACK_INTENT_TEST)
if [[ -n "${PLAYBACK_BASELINE_CARPLAY_FILE:-}" ]]; then
    baseline_sources+=(-D ELK_CARPLAY_PRESENTATION_BASELINE "$PLAYBACK_BASELINE_CARPLAY_FILE")
fi
xcrun swiftc "${baseline_sources[@]}" -Onone -g -parse-as-library -swift-version 6 -strict-concurrency=complete -default-isolation MainActor \
    "$project_root/elk/Models/MusicModels.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" \
    "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$project_root/elk/Models/LibraryIdentityAlias.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/elk/Services/MusicSourceService.swift" \
    "$project_root/elk/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/elk/Library/UnifiedRecordingStore.swift" \
    "$project_root/elk/Library/LibraryBrowseLifecycle.swift" \
    "$project_root/elk/Library/LibraryPersistence.swift" \
    "$project_root/elk/Library/LibraryReadSnapshot.swift" \
    "$project_root/elk/Library/LibraryReadStore.swift" \
    "$project_root/elk/Library/LibraryReceiptHydrator.swift" \
    "$project_root/elk/Library/LibraryCommitTicket.swift" \
    "$project_root/elk/Library/LibraryWriteHooks.swift" \
    "$project_root/elk/Library/BackgroundLibraryWriter.swift" \
    "$project_root/elk/Library/AccountPlaylistImporter.swift" \
    "$project_root/elk/Library/RecentPlaybackHistory.swift" \
    "$project_root/elk/Library/LocalEntityStore.swift" \
    "$project_root/elk/Library/LocalEntityEngine.swift" \
    "$project_root/elk/Library/LibraryWriteReceipt.swift" \
    "$project_root/elk/Library/LocalEntityEngine+Legacy.swift" \
    "$project_root/elk/Library/LocalEntityEngine+Aliases.swift" \
    "$project_root/elk/Library/BackgroundLibraryWriteError.swift" \
    "$project_root/elk/Data/CatalogSearchImporter.swift" \
    "$project_root/elk/Services/Unlock/PyncmdClient.swift" \
    "$project_root/elk/Services/Unlock/YouTubeUnlockProvider.swift" \
    "$project_root/elk/Playback/UnblockService.swift" \
    "$project_root/elk/Playback/PlaybackResolutionPlan.swift" \
    "$project_root/elk/Playback/PlaybackEngine.swift" \
    "$project_root/elk/Playback/AVPlayerPlaybackEngine.swift" \
    "$project_root/elk/Playback/PlaybackDispatcher.swift" \
    "$project_root/elk/Playback/PlaybackAudition.swift" \
    "$project_root/elk/Playback/MusicKitPlaybackEngine.swift" \
    "$project_root/elk/Services/AppleMusic/AppleMusicAccessError.swift" \
    "$project_root/elk/Playback/UnlockFailurePlaybackPolicy.swift" \
    "$project_root/elk/Playback/LocalAutoplayRanking.swift" \
    "$project_root/elk/Lyrics/LyricsModels.swift" \
    "$project_root/elk/Sharing/LyricsShareSelection.swift" \
    "${PLAYBACK_CONTROLLER_SOURCE:-$project_root/elk/Playback/PlayerController.swift}" \
    "$project_root/elk/Services/MusicExperimentStore.swift" \
    "$project_root/script/check_playback_intent.swift" \
    "$project_root/script/check_playback_modes.swift" \
    "$project_root/script/check_playback_failure.swift" \
    "$project_root/script/check_playback_audition.swift" \
    "$project_root/script/check_native_playback.swift" -o "$probe_dir/probe"
"$probe_dir/probe" "$@"
