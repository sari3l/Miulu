#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -n "${CARPLAY_PROBE_OUTPUT_DIR:-}" ]]; then
    probe_dir="$CARPLAY_PROBE_OUTPUT_DIR"
    mkdir -p "$probe_dir"
else
    probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-carplay.XXXXXX")"
    trap 'rm -rf "$probe_dir"' EXIT
fi
source "$project_root/script/support/BrowseProbeCompiler.sh"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
compile_browse_probe -default-isolation MainActor -O -swift-version 6 -strict-concurrency=complete -parse-as-library -D MIULU_CARPLAY_TEST \
    "$project_root/Miulu/Library/LibraryReceiptHydrator.swift" \
    "$project_root/Miulu/Library/LocalLibraryIdentityStore.swift" \
    "$project_root/Miulu/Library/BackgroundLibraryWriteError.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine+Legacy.swift" \
    "$project_root/Miulu/Library/LibraryWriteReceipt.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine+Aliases.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine.swift" \
    "$project_root/Miulu/Library/LocalEntityStore.swift" \
    "$project_root/Miulu/Library/UnifiedRecordingStore.swift" \
    "$project_root/Miulu/Models/MusicModels.swift" \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Library/LibraryBrowseCache.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
    "$project_root/Miulu/Models/MusicDisplayText.swift" \
    "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/Miulu/Services/MusicSourceService.swift" \
    "$project_root/Miulu/Features/Browse/MusicDiscoveryStore.swift" \
    "$project_root/Miulu/Features/Browse/MusicDiscoveryTheme.swift" \
    "$project_root/Miulu/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/Miulu/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/Miulu/Features/Catalog/RelatedArtistDerivation.swift" \
    "$project_root/Miulu/Library/LibraryBrowseIndex.swift" \
    "$project_root/Miulu/Library/LibraryReadStore.swift" \
    "$project_root/Miulu/Library/LibraryPersistence.swift" \
    "$project_root/Miulu/Library/LibraryBrowseLifecycle.swift" \
    "$project_root/Miulu/CarPlay/CarPlayLibrarySnapshot.swift" \
    "$project_root/Miulu/CarPlay/CarPlayBrowseCoordinator.swift" \
    "$project_root/script/check_carplay.swift" \
    -o "$probe_dir/check-carplay"
if [[ "${CARPLAY_PROBE_COMPILE_ONLY:-0}" == "1" ]]; then exit 0; fi
"$probe_dir/check-carplay"
python3 - "$project_root" "${1:-}" <<'PY'
import pathlib, plistlib, subprocess, sys
root = pathlib.Path(sys.argv[1])
info = root / 'Configuration/Info-iOS.plist'
if sys.argv[2]:
    info = pathlib.Path(sys.argv[2]) / 'Info.plist'
with info.open('rb') as f:
    plist = plistlib.load(f)
scene = plist['UIApplicationSceneManifest']['UISceneConfigurations']['CPTemplateApplicationSceneSessionRoleApplication'][0]
assert scene['UISceneClassName'] == 'CPTemplateApplicationScene'
assert scene['UISceneDelegateClassName'].endswith('.CarPlaySceneDelegate')
assert 'audio' in plist['UIBackgroundModes']
with (root / 'Configuration/CarPlay.entitlements').open('rb') as f:
    assert plistlib.load(f)['com.apple.developer.carplay-audio'] is True
print('PASS: CarPlay scene registration and audio entitlement:', info)
if sys.argv[2] and 'iPhoneOS' in plist.get('CFBundleSupportedPlatforms', []):
    app = pathlib.Path(sys.argv[2])
    signed = subprocess.run(['codesign', '-d', '--entitlements', ':-', str(app)],
                            check=True, capture_output=True)
    entitlement = 'com.apple.developer.carplay-audio'
    assert plistlib.loads(signed.stdout).get(entitlement) is True, \
        'The signed iPhone app is missing CarPlay audio; check SDK-specific CODE_SIGN_ENTITLEMENTS overrides'
    profile = subprocess.run(['security', 'cms', '-D', '-i', str(app / 'embedded.mobileprovision')],
                             check=True, capture_output=True)
    assert plistlib.loads(profile.stdout)['Entitlements'].get(entitlement) is True, \
        'The provisioning profile does not grant CarPlay audio'
    print('PASS: CarPlay audio is present in both the signed iPhone app and its provisioning profile')
PY
