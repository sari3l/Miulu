#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -n "${CARPLAY_PROBE_OUTPUT_DIR:-}" ]]; then
    probe_dir="$CARPLAY_PROBE_OUTPUT_DIR"
    mkdir -p "$probe_dir"
else
    probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-carplay.XXXXXX")"
    trap 'rm -rf "$probe_dir"' EXIT
fi
source "$project_root/script/support/BrowseProbeCompiler.sh"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
compile_browse_probe -default-isolation MainActor -O -swift-version 6 -strict-concurrency=complete -parse-as-library -D ELK_CARPLAY_TEST \
    "$project_root/elk/Library/LibraryReceiptHydrator.swift" \
    "$project_root/elk/Library/LocalLibraryIdentityStore.swift" \
    "$project_root/elk/Library/BackgroundLibraryWriteError.swift" \
    "$project_root/elk/Library/LocalEntityEngine+Legacy.swift" \
    "$project_root/elk/Library/LibraryWriteReceipt.swift" \
    "$project_root/elk/Library/LocalEntityEngine+Aliases.swift" \
    "$project_root/elk/Library/LocalEntityEngine.swift" \
    "$project_root/elk/Library/LocalEntityStore.swift" \
    "$project_root/elk/Library/UnifiedRecordingStore.swift" \
    "$project_root/elk/Models/MusicModels.swift" \
    "$project_root/elk/Library/LibraryReadSnapshot.swift" \
    "$project_root/elk/Library/LibraryBrowseCache.swift" \
    "$project_root/elk/Models/LibraryIdentityAlias.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" \
    "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/elk/Services/MusicSourceService.swift" \
    "$project_root/elk/Features/Browse/MusicDiscoveryStore.swift" \
    "$project_root/elk/Features/Browse/MusicDiscoveryTheme.swift" \
    "$project_root/elk/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/elk/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/elk/Features/Catalog/RelatedArtistDerivation.swift" \
    "$project_root/elk/Library/LibraryBrowseIndex.swift" \
    "$project_root/elk/Library/LibraryReadStore.swift" \
    "$project_root/elk/Library/LibraryPersistence.swift" \
    "$project_root/elk/Library/LibraryBrowseLifecycle.swift" \
    "$project_root/elk/CarPlay/CarPlayLibrarySnapshot.swift" \
    "$project_root/elk/CarPlay/CarPlayBrowseCoordinator.swift" \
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
