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
account_store=elk/Accounts/MusicAccountStore.swift
netease_service=elk/Services/Netease/NeteaseMusicService.swift
netease_playback_policy=elk/Services/Netease/NeteasePlaybackAvailabilityPolicy.swift
joox_service=elk/Services/Joox/JooxMusicService.swift
joox_catalog_client=elk/Services/Joox/JooxCatalogClient.swift
qq_service=elk/Services/QQMusic/QQMusicService.swift
radio_view=elk/Features/Radio/Views/RadioView.swift
music_models=elk/Models/MusicModels.swift
artists_view=elk/Features/Library/Views/ArtistsView.swift
artist_detail_view=elk/Features/Details/Views/ArtistDetailView.swift
pyncmd_client=elk/Services/Unlock/PyncmdClient.swift
unlock_service=elk/Playback/UnblockService.swift
player_controller=elk/Playback/PlayerController.swift
qq_fallback_policy=elk/Playback/QQPlaybackFallbackPolicy.swift

require_pattern 'let catalogSources: \[CatalogSource\] = \[\.netease, \.qq, \.joox\]' \
    "$source_contract" \
    'catalog sources must contain NetEase, QQ, and Joox'
require_pattern 'let accountSources: \[CatalogSource\] = \[\.netease, \.qq\]' \
    "$source_contract" \
    'only NetEase and QQ may participate in account flows'

require_pattern 'nonisolated struct MusicRadioStationSnapshot' \
    "$source_contract" \
    'radio stations must use provider-owned snapshots'
require_pattern 'var id: String \{ "\\\(source\.rawValue\):radio:\\\(externalID\)" \}' \
    "$source_contract" \
    'radio station identity must preserve its provider id'
require_pattern 'nonisolated struct MusicRadioSectionSnapshot' \
    "$source_contract" \
    'radio sections must preserve provider grouping'
require_pattern 'var id: String \{ "\\\(source\.rawValue\):radio-section:\\\(externalID\)" \}' \
    "$source_contract" \
    'radio section identity must preserve its provider id'
require_pattern 'nonisolated protocol MusicRadioService: Sendable' \
    "$source_contract" \
    'radio must remain independent from home recommendations'
require_pattern 'func radioSections\(' \
    "$source_contract" \
    'radio services must expose station sections'
require_pattern 'func radioTracks\(' \
    "$source_contract" \
    'radio services must expose station tracks'
require_pattern 'func radioService\(' \
    "$source_contract" \
    'the source registry must expose radio capability'
require_pattern 'case \.netease: netease as\? any MusicRadioService' \
    "$source_contract" \
    'NetEase must provide radio through its source service'
require_pattern 'case \.qq: qq as\? any MusicRadioService' \
    "$source_contract" \
    'QQ must provide radio through its source service'

require_pattern 'registry\.radioService\(for: source\)' \
    "$account_store" \
    'radio loading must route through the source registry'
require_pattern 'service\.radioSections\(for: account\)' \
    "$account_store" \
    'radio sections must receive the matching optional account'
require_pattern 'service\.radioTracks\(for: station, account: account\)' \
    "$account_store" \
    'radio tracks must preserve station and account scope'

require_pattern 'MusicRadioService, MusicCategorizedSearchSourceService' \
    "$netease_service" \
    'NetEase must implement radio capability'
require_pattern '/djradio/recommend/v1' \
    "$netease_service" \
    'NetEase stations must use the djradio recommendation endpoint'
require_pattern '/dj/program/byradio' \
    "$netease_service" \
    'NetEase station playback must use the djradio program endpoint'
require_pattern 'URLQueryItem\(name: "radioId"' \
    "$netease_service" \
    'NetEase program requests must preserve the station id'
require_pattern 'NeteasePlaybackAvailabilityPolicy\.isRestrictedPreview' \
    "$netease_service" \
    'NetEase 30-second previews must be rejected before returning the official URL'
require_pattern 'restrictedPreviewDurationMilliseconds: Int64 = 30_000' \
    "$netease_playback_policy" \
    'NetEase must classify the 30-second response as a restricted preview'
require_pattern 'restrictedPreviewToleranceMilliseconds: Int64 = 1_000' \
    "$netease_playback_policy" \
    'NetEase restricted-preview detection must allow provider timing drift'
require_pattern 'hasFreeTrialInfo: item\.freeTrialInfo != nil' \
    "$netease_service" \
    'NetEase must honor the provider free-trial marker when rejecting previews'
require_pattern 'expectedDuration: request\.duration' \
    "$netease_service" \
    'NetEase preview fallback must compare the response with the catalog duration'

netease_playback_routes="$({
    awk '
        /private func playbackRoutes\(for source: CatalogSource\)/ { in_function = 1; next }
        in_function && /case \.netease:/ {
            getline
            gsub(/^[[:space:]]+|[[:space:]]+$/, "")
            print
            exit
        }
    ' "$player_controller"
} )"
if [[ "$netease_playback_routes" != '[.official, .unlock]' ]]; then
    echo 'contract failed: NetEase playback must fall back from official to unlock' >&2
    exit 1
fi

require_pattern 'MusicSearchSuggestionSourceService, MusicRadioService' \
    "$qq_service" \
    'QQ Music must implement radio capability'
require_pattern 'module: "pf\.radiosvr"' \
    "$qq_service" \
    'QQ Music station lists must use pf.radiosvr'
require_pattern 'method: "GetRadiolist"' \
    "$qq_service" \
    'QQ Music station lists must use GetRadiolist'
require_pattern 'module: "music\.radioProxy\.MbTrackRadioSvr"' \
    "$qq_service" \
    'QQ Music station playback must use the radio proxy module'
require_pattern 'method: "get_radio_track"' \
    "$qq_service" \
    'QQ Music station playback must use get_radio_track'
require_pattern 'let tracks = mapSearchTracks\(rawTracks\)' \
    "$qq_service" \
    'QQ Music radio tracks must use canonical track mapping'

reject_pattern 'homeRecommendations\(' \
    "$radio_view" \
    'radio must not reuse home recommendation data'
require_pattern 'radioSections\(' \
    "$radio_view" \
    'radio UI must load the dedicated radio catalogue'
require_pattern 'radioTracks\(' \
    "$radio_view" \
    'radio playback must load the selected station'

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
require_pattern '^import CryptoKit$' \
    "$qq_service" \
    'QQ Music signed transport must use CryptoKit'
require_pattern 'https://u\.y\.qq\.com/cgi-bin/musics\.fcg' \
    "$qq_service" \
    'QQ Music resources must use the current musics.fcg endpoint'
require_pattern 'let usesOfficialEncryptedTransport = endpoints == nil' \
    "$qq_service" \
    'resource requests must default to the signed transport while explicit login endpoints remain plaintext'
require_pattern 'endpoints: Self\.loginExchangeURLs' \
    "$qq_service" \
    'QQ Music login exchange must keep its explicit musicu endpoint fallback'
require_pattern 'URLQueryItem\(name: "encoding", value: "ag-1"\)' \
    "$qq_service" \
    'QQ Music signed resources must request ag-1 response encoding'
require_pattern 'URLQueryItem\(name: "sign", value: musicSSign\(payload\)\)' \
    "$qq_service" \
    'QQ Music signed resources must sign the exact serialized payload'
require_pattern 'requestContentType = "text/plain"' \
    "$qq_service" \
    'QQ Music encrypted requests must use the website text/plain content type'
require_pattern 'private static let musicSAESKeyHex = "bd305f10d0ff74b6ef54dab835b5e1cf"' \
    "$qq_service" \
    'QQ Music encrypted requests must use the current AES-128 key'
require_pattern 'let nonce = AES\.GCM\.Nonce\(\)' \
    "$qq_service" \
    'QQ Music encrypted requests must generate a fresh secure 12-byte GCM nonce'
require_pattern 'let sealedBox = try AES\.GCM\.seal' \
    "$qq_service" \
    'QQ Music requests must use AES-GCM authentication'
require_pattern 'combined\.base64EncodedString\(\)' \
    "$qq_service" \
    'QQ Music must send nonce, ciphertext, and tag as standard Base64 text'
require_pattern 'Array\(Insecure\.SHA1\.hash\(data: payload\)\)' \
    "$qq_service" \
    'QQ Music zzc signing must hash the posted JSON bytes with SHA-1'
require_pattern 'let prefixIndexes = \[23, 14, 6, 36, 16, 40, 7, 19\]' \
    "$qq_service" \
    'QQ Music zzc signing must preserve the current prefix permutation'
require_pattern '89, 39, 179, 150, 218, 82, 58, 252, 177, 52,' \
    "$qq_service" \
    'QQ Music zzc signing must preserve the first half of the current scramble bytes'
require_pattern '186, 123, 120, 64, 242, 133, 143, 161, 121, 179,' \
    "$qq_service" \
    'QQ Music zzc signing must preserve the second half of the current scramble bytes'
require_pattern 'let suffixIndexes = \[16, 1, 32, 12, 19, 27, 8, 5\]' \
    "$qq_service" \
    'QQ Music zzc signing must preserve the current suffix permutation'
require_pattern '"7a3f8c1d5e9b2f0a6c4d7e8b1f3a5c9d0e2b6f4a81"' \
    "$qq_service" \
    'QQ Music ag-1 responses must use the current 21-byte XOR key'
require_pattern 'byte \^ key\[index % key\.count\]' \
    "$qq_service" \
    'QQ Music ag-1 responses must use the full repeating XOR key'
reject_pattern 'musicUPlaybackCommon|unsigned native|compatibility transport' \
    "$qq_service" \
    'QQ Music resources must not retain the obsolete unsigned compatibility transport'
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
require_pattern 'method: "GetUrl"' \
    "$qq_service" \
    'QQ Music playback must use the current GetUrl contract'
require_pattern 'module: "music\.vkey\.GetEVkey"' \
    "$qq_service" \
    'QQ Music playback must target the current GetEVkey module'
reject_pattern '"filename":|CgiGetVkey|CgiGetEVkey|UrlGetVkey' \
    "$qq_service" \
    'QQ Music full playback must not retain legacy filename guesses or vkey methods'
require_pattern '"songtype":' \
    "$qq_service" \
    'QQ Music playback must send the provider song type expected by GetUrl'
require_pattern '"xcdn": 1' \
    "$qq_service" \
    'QQ Music playback must request the current CDN response shape'
require_pattern 'let snapshot = try await authenticatedCredentialSnapshot\(\)' \
    "$qq_service" \
    'QQ Music playback must require the current website login boundary'
require_pattern 'module: "music\.srfDissInfo\.aiDissInfo"' \
    "$qq_service" \
    'QQ Music playlist detail must use the current aiDissInfo module'
require_pattern 'method: "uniform_get_Dissinfo"' \
    "$qq_service" \
    'QQ Music playlist detail must use the current uniform_get_Dissinfo method'
reject_pattern 'music\.srfDissInfo\.DissInfo|method: "CgiGetDiss"' \
    "$qq_service" \
    'QQ Music playlist detail must not retain the legacy CgiGetDiss contract'
require_pattern 'parameter\["songMID"\]' \
    "$qq_service" \
    'QQ Music lyrics must use the current songMID spelling'
require_pattern 'parameter\["songID"\]' \
    "$qq_service" \
    'QQ Music lyrics must preserve numeric songID semantics'
require_pattern 'var artworkURL: String\?' \
    "$music_models" \
    'persisted artists must expose a resolved artwork URL'
require_pattern 'source == \.qq' \
    "$music_models" \
    'older QQ artist records must resolve artwork from their provider id'
require_pattern 'T001R300x300M000' \
    "$music_models" \
    'older QQ artist records must use the current singer artwork template'
require_pattern 'url: artist\.artworkURL' \
    "$artists_view" \
    'the artist library must render resolved provider artwork'
require_pattern 'artworkURL: artist\.artworkURL' \
    "$artist_detail_view" \
    'artist detail must render resolved provider artwork'

qq_sign_vector="$({
    python3 - <<'PY'
import base64
import hashlib

payload = b"abc"
digest = hashlib.sha1(payload).digest()
hex_digest = hashlib.sha1(payload).hexdigest().upper()
prefix = "".join(hex_digest[index] for index in [23, 14, 6, 36, 16, 40, 7, 19] if index < len(hex_digest))
scramble = [89, 39, 179, 150, 218, 82, 58, 252, 177, 52, 186, 123, 120, 64, 242, 133, 143, 161, 121, 179]
middle = base64.b64encode(bytes(left ^ right for left, right in zip(scramble, digest))).decode().translate(str.maketrans("", "", "/+="))
suffix = "".join(hex_digest[index] for index in [16, 1, 32, 12, 19, 27, 8, 5])
print(("zzc" + prefix + middle + suffix).lower())
PY
} )"
if [[ "$qq_sign_vector" != 'zzc163db6e8l6noj1uu5ylcp8kabaw6rnxos4b998e04e' ]]; then
    echo 'contract failed: QQ Music zzc signing vector changed' >&2
    exit 1
fi

require_pattern 'enum UnblockChannel' \
    "$unlock_service" \
    'unlock channels must remain separate from catalog sources'
require_pattern 'case pyncmd' \
    "$unlock_service" \
    'pyncmd must remain the active unlock channel'
require_pattern 'PyncmdClient\.shared\.stream' \
    "$unlock_service" \
    'unlock playback must route through the pyncmd client'
require_pattern 'case playbackPermissionDenied' \
    "$source_contract" \
    'QQ entitlement denial must remain a typed service error'
require_pattern 'case 104003:' \
    "$qq_fallback_policy" \
    'QQ playback code 104003 must remain explicitly classified'
require_pattern '\.playbackPermissionDenied' \
    "$qq_fallback_policy" \
    'QQ playback code 104003 must map to the typed entitlement error'
require_pattern 'let title: String' \
    "$unlock_service" \
    'QQ unlock queries must carry display metadata instead of provider credentials'
require_pattern 'let artists: \[String\]' \
    "$unlock_service" \
    'QQ unlock queries must carry artists for strict recording matching'
require_pattern 'let album: String' \
    "$unlock_service" \
    'QQ unlock queries must carry album evidence for recording matching'
require_pattern 'let duration: TimeInterval' \
    "$unlock_service" \
    'QQ unlock queries must carry duration evidence for recording matching'
require_pattern 'guard query\.source == \.qq else \{ return nil \}' \
    "$unlock_service" \
    'metadata fallback must be scoped to QQ Music'
require_pattern 'source: \.joox' \
    "$unlock_service" \
    'QQ entitlement fallback must search a supported unlock catalog'
require_pattern 'normalizedMatchText' \
    "$unlock_service" \
    'QQ entitlement fallback must normalize metadata before matching'
require_pattern 'case \.qq:[[:space:]]*$' \
    "$player_controller" \
    'the playback router must keep an explicit QQ policy'
require_pattern 'static let routes: \[PlaybackRoute\] = \[\.official, \.unlock\]' \
    "$qq_fallback_policy" \
    'QQ playback must make UnlockService available after the official request'
require_pattern 'QQPlaybackFallbackPolicy\.shouldAdvanceToUnlock' \
    "$player_controller" \
    'QQ playback fallback must inspect the official failure before advancing'
require_pattern 'fallbackReason\(for error: Error\)' \
    "$qq_fallback_policy" \
    'QQ playback must classify song-level failures before advancing to UnlockService'
require_pattern 'QQPlaybackFallbackPolicy\.validateCredentialRevision' \
    "$qq_service" \
    'stale authenticated QQ responses must be cancelled before error classification'
require_pattern 'QQPlaybackFallbackPolicy\.runtimeFallbackRoutes' \
    "$player_controller" \
    'a successful QQ official URL must not retain a runtime unlock fallback'
require_pattern 'let requestedLimit = min\(limit, 99\)' \
    "$pyncmd_client" \
    'pyncmd search requests must respect the current maximum result count'

require_pattern 'ModelConfiguration\(' \
    elk/App/ElkApp.swift \
    'the app must configure a persistent SwiftData store'
require_pattern '"elk-v2"' \
    elk/App/ElkApp.swift \
    'clean V2 data must use an independent store configuration'
require_pattern '\.environment\(library\)' \
    elk/App/ElkApp.swift \
    'the shared library store must be injected into the SwiftUI environment'

"$project_root/script/check_qq_unlock_fallback.sh"
"$project_root/script/check_netease_unlock_fallback.sh"
"$project_root/script/check_unlock_failure_playback.sh"

echo 'Music source contract verified: restricted NetEase previews and QQ song-level failures use unlock, and pyncmd maps only netease/joox'
