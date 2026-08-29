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

require_pattern 'let catalogSources: \[CatalogSource\] = \[\.netease, \.qq, \.joox\]' \
    elk/Services/MusicSourceService.swift \
    'catalog sources must contain NetEase, QQ, and Joox'
require_pattern 'let accountSources: \[CatalogSource\] = \[\.netease, \.qq\]' \
    elk/Services/MusicSourceService.swift \
    'account sources must contain only NetEase and QQ'
require_pattern 'registry\.accountSources' \
    elk/Accounts/MusicAccountStore.swift \
    'account state must be driven only by accountSources'
require_pattern 'accountService\(for:' \
    elk/Accounts/MusicAccountStore.swift \
    'account flows must use the account-only registry capability'

require_pattern 'actor JooxMusicService: MusicCatalogSourceService' \
    elk/Services/Joox/JooxMusicService.swift \
    'Joox must be catalog-only'
reject_pattern 'MusicAccountService|MusicSourceService|func restoreAccount|func beginQRCodeLogin|SecureCredentialStore' \
    elk/Services/Joox/JooxMusicService.swift \
    'Joox must not own account, login, or Keychain behavior'
require_pattern 'client\.search\(query, source: \.joox, limit: limit\)' \
    elk/Services/Joox/JooxMusicService.swift \
    'Joox search must route through pyncmd'
require_pattern 'playbackID: \$0\.id' \
    elk/Services/Joox/JooxMusicService.swift \
    'Joox playback must use the current id field, not deprecated url_id'
require_pattern 'actor PyncmdArtworkCache' \
    elk/Services/Unlock/PyncmdArtworkCache.swift \
    'Joox artwork must use an isolated cache service'
require_pattern 'NSCache<NSString, NSData>' \
    elk/Services/Unlock/PyncmdArtworkCache.swift \
    'Joox artwork must keep a bounded memory cache'
require_pattern '\.cachesDirectory' \
    elk/Services/Unlock/PyncmdArtworkCache.swift \
    'Joox artwork must persist image data in Library/Caches'
require_pattern 'private var inFlight:' \
    elk/Services/Unlock/PyncmdArtworkCache.swift \
    'concurrent requests for the same Joox artwork must be coalesced'
require_pattern 'PyncmdArtworkCache\.shared\.prefetch' \
    elk/Views/SearchView.swift \
    'Joox search results must batch-prefetch album artwork'
require_pattern 'result\.artworkReference' \
    elk/Data/CatalogSearchImporter.swift \
    'imported Joox tracks must retain their logical artwork reference'
require_pattern 'PyncmdArtworkRequest\(reference:' \
    elk/Views/Components.swift \
    'ArtworkView must resolve persisted pyncmd artwork references'

require_pattern 'case \.netease: self = \.netease' \
    elk/Services/Unlock/PyncmdClient.swift \
    'pyncmd must map NetEase to netease'
require_pattern 'case \.qq: self = \.tencent' \
    elk/Services/Unlock/PyncmdClient.swift \
    'pyncmd must map QQ Music to tencent'
require_pattern 'case \.joox: self = \.joox' \
    elk/Services/Unlock/PyncmdClient.swift \
    'pyncmd must map Joox to joox'
require_pattern 'URLSessionConfiguration\.ephemeral' \
    elk/Services/Unlock/PyncmdClient.swift \
    'pyncmd must use an ephemeral URL session'
require_pattern 'func search\(' \
    elk/Services/Unlock/PyncmdClient.swift \
    'pyncmd must expose search API'
require_pattern 'func stream\(' \
    elk/Services/Unlock/PyncmdClient.swift \
    'pyncmd must expose song URL API'
require_pattern 'func artwork\(' \
    elk/Services/Unlock/PyncmdClient.swift \
    'pyncmd must expose picture API'
require_pattern 'func lyrics\(' \
    elk/Services/Unlock/PyncmdClient.swift \
    'pyncmd must expose lyric API'
require_pattern 'Array\(songs\.prefix\(requestedLimit\)\)' \
    elk/Services/Unlock/PyncmdClient.swift \
    'pyncmd search must enforce the requested limit client-side'
require_pattern 'let responseSize = positiveInteger\(object\["size"\]\)' \
    elk/Services/Unlock/PyncmdClient.swift \
    'pyncmd song responses must validate stream size'
require_pattern 'url\.scheme\?\.lowercased\(\) == "https"' \
    elk/Services/Unlock/PyncmdClient.swift \
    'pyncmd response URLs must use HTTPS'
require_pattern 'let detail = object\["detail"\]' \
    elk/Services/Unlock/PyncmdClient.swift \
    'pyncmd must surface detail-shaped API errors'

require_pattern 'enum UnblockChannel' \
    elk/Playback/UnblockService.swift \
    'unlock providers must be represented separately from CatalogSource'
require_pattern 'case pyncmd' \
    elk/Playback/UnblockService.swift \
    'pyncmd must be the active UnlockService channel'
require_pattern 'PyncmdClient\.shared\.stream' \
    elk/Playback/UnblockService.swift \
    'UnlockService song resolution must use PyncmdClient'

require_pattern 'case \.netease, \.qq:[[:space:]]*$' \
    elk/Playback/PlayerController.swift \
    'NetEase and QQ must share official-first routing'
require_pattern '\[\.official, \.unlock\]' \
    elk/Playback/PlayerController.swift \
    'NetEase and QQ must try official playback before UnlockService'
require_pattern 'case \.joox:[[:space:]]*$' \
    elk/Playback/PlayerController.swift \
    'Joox must have an explicit playback route'
require_pattern '\[\.unlock\]' \
    elk/Playback/PlayerController.swift \
    'Joox playback must use only UnlockService'
require_pattern 'var isUsingUnlock: Bool' \
    elk/Playback/PlayerController.swift \
    'UI may observe internal playback provenance without selecting a provider'
require_pattern 'func selectPlaybackQuality\(_ quality: PlaybackQuality\)' \
    elk/Playback/PlayerController.swift \
    'unlock quality switching must remain available'

reject_pattern 'pyncmd' \
    elk/Models/MusicModels.swift \
    'pyncmd must never be a CatalogSource'
reject_pattern 'PlaybackResolutionSource|preferredResolutionSource|resolutionSource:' \
    elk \
    'users must not select or persist an unlock provider as a playback source'
reject_pattern 'PlaybackResolutionMenu|playbackResolutionContextMenu|解析源' \
    elk/Views \
    'playback resolver context menus must be removed'
reject_pattern 'Kuwo|kuwo|酷我|Kugou|kugou|酷狗' \
    elk \
    'removed third-party providers must not remain in app sources'

echo 'Music source contract verified: official sources are isolated; Joox uses pyncmd through UnlockService'
