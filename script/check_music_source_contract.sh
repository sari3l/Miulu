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
joox_catalog_client=elk/Services/Joox/JooxCatalogClient.swift
qq_service=elk/Services/QQMusic/QQMusicService.swift
pyncmd_client=elk/Services/Unlock/PyncmdClient.swift
unlock_service=elk/Playback/UnblockService.swift

require_pattern 'let catalogSources: \[CatalogSource\] = \[\.netease, \.qq, \.joox\]' \
    "$source_contract" \
    'catalog sources must contain NetEase, QQ, and Joox'
require_pattern 'let accountSources: \[CatalogSource\] = \[\.netease, \.qq\]' \
    "$source_contract" \
    'only NetEase and QQ may participate in account flows'

require_pattern 'actor JooxMusicService: MusicCatalogDetailService' \
    "$joox_service" \
    'Joox must remain a catalog-only service with read-only detail support'
reject_pattern 'MusicAccountService|func restoreAccount|func beginQRCodeLogin|SecureCredentialStore' \
    "$joox_service" \
    'Joox must not own login, account, or credential behavior'
require_pattern 'func search\(' \
    "$joox_service" \
    'Joox must expose catalog search'
require_pattern 'page: Int' \
    "$joox_service" \
    'Joox search must expose provider pagination'
require_pattern 'catalogClient\.search\(query\)' \
    "$joox_service" \
    'Joox search must use the read-only JOOX catalog client'
require_pattern 'func albumTracks\(' \
    "$joox_service" \
    'Joox must expose album tracks by provider id'
require_pattern 'func artistContent\(' \
    "$joox_service" \
    'Joox must expose artist tracks and albums by provider id'
require_pattern 'providerID: item\.albumID' \
    "$joox_service" \
    'Joox albums must preserve their real provider id'
require_pattern 'providerID: item\.id' \
    "$joox_service" \
    'Joox artists must preserve their real provider id'
require_pattern 'MusicTrackSnapshot\(' \
    "$joox_service" \
    'Joox search results must use the canonical mapping layer'
require_pattern 'pictureID: artworkURL' \
    "$joox_service" \
    'Joox must preserve the catalog artwork URL'
require_pattern 'lyricID: item\.id' \
    "$joox_service" \
    'Joox lyrics must use the current catalog track id'
require_pattern 'playbackID: item\.id' \
    "$joox_service" \
    'Joox playback must use the current pyncmd track id'
require_pattern 'URLSessionConfiguration\.ephemeral' \
    "$joox_catalog_client" \
    'Joox catalog transport must not share provider account cookies'
require_pattern 'private static let host = "cache\.api\.joox\.com"' \
    "$joox_catalog_client" \
    'Joox catalog requests must remain on the configured HTTPS host'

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

if [[ "$pyncmd_sources" != "netease joox" ]]; then
    echo "contract failed: pyncmd sources must be exactly netease and joox" >&2
    exit 1
fi

require_pattern 'case \.netease: self = \.netease' \
    "$pyncmd_client" \
    'pyncmd must map NetEase to netease'
require_pattern 'case \.joox: self = \.joox' \
    "$pyncmd_client" \
    'pyncmd must map Joox to joox'
require_pattern 'case \.mock, \.qq, \.spotify: return nil' \
    "$pyncmd_client" \
    'QQ Music and other unsupported catalogs must not be mapped into pyncmd'
reject_pattern 'case tencent|self = \.tencent' \
    "$pyncmd_client" \
    'the rejected Tencent pyncmd source must not remain in the capability model'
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

require_pattern 'actor QQMusicService: MusicSourceService' \
    "$qq_service" \
    'QQ Music must remain an official source service'
require_pattern 'requestKey: "music\.search\.SearchCgiService"' \
    "$qq_service" \
    'QQ Music search must use its module name as the musicu request key'
require_pattern 'module: "music\.search\.SearchCgiService"' \
    "$qq_service" \
    'QQ Music search must target SearchCgiService'
reject_pattern '"remoteplace"|"new_json"' \
    "$qq_service" \
    'QQ Music search must not send legacy parameters that empty current results'
require_pattern 'common: \[String: Any\]\? = nil' \
    "$qq_service" \
    'QQ Music musicu transport must allow requests to omit comm'
require_pattern 'method: "CgiGetVkey"' \
    "$qq_service" \
    'QQ Music playback must use CgiGetVkey as its primary contract'
require_pattern 'module: "vkey\.GetVkeyServer"' \
    "$qq_service" \
    'QQ Music playback must target the current GetVkeyServer module'
require_pattern '"filename":' \
    "$qq_service" \
    'QQ Music playback must send the filename values expected by CgiGetVkey'
require_pattern '"songtype":' \
    "$qq_service" \
    'QQ Music playback must send the songtype values expected by CgiGetVkey'
reject_pattern 'method: "GetUrl"' \
    "$qq_service" \
    'QQ Music playback must not keep the obsolete GetEVkey/GetUrl contract'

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

echo 'Music source contract verified: QQ playback is official-only and pyncmd maps only netease/joox'
