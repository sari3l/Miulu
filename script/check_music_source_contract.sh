#!/usr/bin/env bash
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root"

require_pattern() {
    local pattern="$1"
    local file="$2"
    local message="$3"
    if ! rg -q "$pattern" "$file"; then
        echo "contract failed: $message" >&2
        exit 1
    fi
}

reject_pattern() {
    local pattern="$1"
    local file="$2"
    local message="$3"
    if rg -q "$pattern" "$file"; then
        echo "contract failed: $message" >&2
        exit 1
    fi
}

source_contract=elk/Services/MusicSourceService.swift
joox_service=elk/Services/Joox/JooxMusicService.swift
pyncmd_client=elk/Services/Unlock/PyncmdClient.swift
unlock_service=elk/Playback/UnblockService.swift

require_pattern 'let catalogSources: \[CatalogSource\] = \[\.netease, \.qq, \.joox\]' \
    "$source_contract" \
    'catalog sources must contain NetEase, QQ, and Joox'
require_pattern 'let accountSources: \[CatalogSource\] = \[\.netease, \.qq\]' \
    "$source_contract" \
    'only NetEase and QQ may participate in account flows'

require_pattern 'actor JooxMusicService: MusicCatalogSourceService' \
    "$joox_service" \
    'Joox must remain a catalog-only service'
reject_pattern 'MusicAccountService|func restoreAccount|func beginQRCodeLogin|SecureCredentialStore' \
    "$joox_service" \
    'Joox must not own login, account, or credential behavior'
require_pattern 'func search\(_ query: String, limit: Int\) async throws -> \[MusicTrackSnapshot\]' \
    "$joox_service" \
    'Joox search must map provider data into the canonical track snapshot'
require_pattern 'client\.search\(query, source: \.joox, limit: limit\)' \
    "$joox_service" \
    'Joox search must route through the pyncmd Joox API'
require_pattern 'MusicTrackSnapshot\(' \
    "$joox_service" \
    'Joox search results must use the canonical mapping layer'
require_pattern 'pictureID: \$0\.pictureID' \
    "$joox_service" \
    'Joox must preserve the picture identifier returned by pyncmd'
require_pattern 'lyricID: \$0\.lyricID' \
    "$joox_service" \
    'Joox must preserve the lyric identifier returned by pyncmd'
require_pattern 'playbackID: \$0\.id' \
    "$joox_service" \
    'Joox playback must use the current pyncmd track id'

pyncmd_sources="$({
    awk '
        /enum PyncmdSource:/ { in_enum = 1; next }
        in_enum && /^}/ { exit }
        in_enum && /^[[:space:]]*init/ { exit }
        in_enum && /^[[:space:]]*case[[:space:]]+/ {
            line = $0
            sub(/^[[:space:]]*case[[:space:]]+/, "", line)
            sub(/[[:space:]].*$/, "", line)
            print line
        }
    ' "$pyncmd_client"
} | paste -sd ' ' -)"

if [[ "$pyncmd_sources" != "netease tencent joox" ]]; then
    echo "contract failed: pyncmd sources must be exactly netease, tencent, and joox" >&2
    exit 1
fi

require_pattern 'case \.netease: self = \.netease' \
    "$pyncmd_client" \
    'pyncmd must map NetEase to netease'
require_pattern 'case \.qq: self = \.tencent' \
    "$pyncmd_client" \
    'pyncmd must map QQ Music to tencent'
require_pattern 'case \.joox: self = \.joox' \
    "$pyncmd_client" \
    'pyncmd must map Joox to joox'
require_pattern 'case \.mock, \.spotify: return nil' \
    "$pyncmd_client" \
    'non-supported catalogs must not be mapped into pyncmd'
require_pattern 'URL\(string: "https://music-api\.gdstudio\.xyz/api\.php"\)' \
    "$pyncmd_client" \
    'pyncmd must use the GD Studio HTTPS endpoint'
require_pattern 'url\.scheme\?\.lowercased\(\) == "https"' \
    "$pyncmd_client" \
    'pyncmd requests and response URLs must require HTTPS'
require_pattern 'url\.host\?\.lowercased\(\) == Self\.apiURL\.host\?\.lowercased\(\)' \
    "$pyncmd_client" \
    'pyncmd requests must remain on the configured GD Studio host'
require_pattern 'URLSessionConfiguration\.ephemeral' \
    "$pyncmd_client" \
    'pyncmd transport must not share provider account cookies'

for api in search stream artwork lyrics; do
    require_pattern "func ${api}\\(" \
        "$pyncmd_client" \
        "pyncmd must expose its ${api} API"
done

require_pattern 'enum UnblockChannel' \
    "$unlock_service" \
    'unlock channels must remain separate from catalog sources'
require_pattern 'case pyncmd' \
    "$unlock_service" \
    'pyncmd must remain the active unlock channel'
require_pattern 'PyncmdClient\.shared\.stream' \
    "$unlock_service" \
    'unlock playback must route through the pyncmd client'

require_pattern 'ModelConfiguration\(' \
    elk/elkApp.swift \
    'the app must configure a persistent SwiftData store'
require_pattern '"elk-v2"' \
    elk/elkApp.swift \
    'clean V2 data must use an independent store configuration'
require_pattern '\.environment\(library\)' \
    elk/elkApp.swift \
    'the shared library store must be injected into the SwiftUI environment'

echo 'Music source contract verified: official sources are isolated and pyncmd maps only netease/tencent/joox'
