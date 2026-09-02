#!/usr/bin/env bash
set -euo pipefail

readonly web_origin='https://y.qq.com'
readonly user_agent='Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/125.0.0.0 Safari/537.36'
readonly project_root="$(cd "$(dirname "$0")/.." && pwd)"

fail() {
    echo "QQ Music web contract failed: $*" >&2
    exit 1
}

for command_name in curl jq file xcrun; do
    command -v "$command_name" >/dev/null 2>&1 \
        || fail "required command is missing: $command_name"
done

signed_probe_directory="$(mktemp -d)"
readonly signed_probe_directory
readonly signed_probe="$signed_probe_directory/qqmusic-musics-probe"
trap 'rm -rf "$signed_probe_directory"' EXIT
xcrun swiftc -parse-as-library \
    "$project_root/script/check_qqmusic_musics_transport.swift" \
    -o "$signed_probe" \
    || fail 'could not compile the signed musics.fcg contract probe'

assert_image_response() {
    local label="$1"
    local image_description="$2"

    case "$image_description" in
        'PNG image data'*|'JPEG image data'*|'GIF image data'*|'RIFF'*'Web/P image'*) ;;
        *) fail "$label returned an empty or unrecognized bitmap image" ;;
    esac
}

request_musics() {
    local label="$1"
    local payload="$2"
    local response

    if ! response="$(
        printf '%s' "$payload" | "$signed_probe"
    )"; then
        fail "$label request could not complete the signed musics.fcg contract"
    fi

    printf '%s' "$response"
}

assert_contract() {
    local label="$1"
    local response="$2"
    local predicate="$3"
    local diagnostic_filter="$4"
    local diagnostic

    if ! jq -e "$predicate" >/dev/null 2>&1 <<<"$response"; then
        echo "QQ Music web contract failed: $label returned an unexpected response shape" >&2
        if diagnostic="$(jq -c "$diagnostic_filter" <<<"$response" 2>/dev/null)"; then
            echo "received: $diagnostic" >&2
        else
            echo 'received: response was not valid JSON' >&2
        fi
        exit 1
    fi

    echo "ok: $label"
}

echo 'Checking QQ Music QR login guides (no polling or authorization)...'

xlogin_url='https://xui.ptlogin2.qq.com/cgi-bin/xlogin?appid=716027609&daid=383&style=33&login_text=%E7%99%BB%E5%BD%95&hide_title_bar=1&hide_border=1&target=self&s_url=https%3A%2F%2Fgraph.qq.com%2Foauth2.0%2Flogin_jump&pt_3rd_aid=100497308&theme=2'
if ! xlogin_headers="$(
    curl --disable \
        --fail \
        --silent \
        --show-error \
        --compressed \
        --connect-timeout 10 \
        --max-time 30 \
        --retry 2 \
        --retry-delay 1 \
        --user-agent "$user_agent" \
        --header 'Referer: https://graph.qq.com/' \
        --dump-header - \
        --output /dev/null \
        "$xlogin_url"
)"; then
    fail 'QQ xlogin preflight could not reach xui.ptlogin2.qq.com'
fi
grep -Eiq '^set-cookie:[[:space:]]*pt_login_sig=[^;[:space:]]+' <<<"$xlogin_headers" \
    || fail 'QQ xlogin preflight did not return pt_login_sig'
xlogin_cookie_header="$(
    tr -d '\r' <<<"$xlogin_headers" \
        | awk '
            tolower(substr($0, 1, 11)) == "set-cookie:" {
                line = substr($0, 12)
                sub(/^[[:space:]]+/, "", line)
                split(line, parts, ";")
                if (index(parts[1], "=") > 1) {
                    if (count++ > 0) printf "; "
                    printf "%s", parts[1]
                }
            }
        '
)"
[[ -n "$xlogin_cookie_header" ]] || fail 'QQ xlogin preflight returned no usable cookies'

qq_qr_url='https://xui.ptlogin2.qq.com/ssl/ptqrshow?appid=716027609&e=2&l=M&s=3&d=72&v=4&t=0.7314159&daid=383&pt_3rd_aid=100497308&u1=https%3A%2F%2Fgraph.qq.com%2Foauth2.0%2Flogin_jump'
if ! qq_qr_response="$(
    curl --disable \
        --fail \
        --silent \
        --compressed \
        --connect-timeout 10 \
        --max-time 30 \
        --retry 2 \
        --retry-delay 1 \
        --user-agent "$user_agent" \
        --header "Referer: $xlogin_url" \
        --header "Cookie: $xlogin_cookie_header" \
        --dump-header - \
        --output >(file -b -) \
        "$qq_qr_url"
)"; then
    fail 'QQ QR guide request could not reach xui.ptlogin2.qq.com'
fi
grep -Eiq '^set-cookie:.*[;[:space:]]qrsig=[^;[:space:]]+' <<<"$qq_qr_response" \
    || fail 'QQ QR guide did not return a non-empty qrsig cookie'
qq_image_description="$(
    grep -E '^(PNG image data|JPEG image data|GIF image data|RIFF.*Web/P image)' \
        <<<"$qq_qr_response" \
        | sed -n '1p'
)"
assert_image_response 'QQ QR guide' "$qq_image_description"
unset xlogin_headers xlogin_cookie_header qq_qr_response qq_image_description
echo 'ok: QQ xlogin session, QR image, and qrsig cookie'

wechat_connect_url='https://open.weixin.qq.com/connect/qrconnect?appid=wx48db31d50e334801&redirect_uri=https%3A%2F%2Fy.qq.com%2Fportal%2Fwx_redirect.html%3Flogin_type%3D2%26surl%3Dhttps%3A%2F%2Fy.qq.com%2F&response_type=code&scope=snsapi_login&state=STATE&href=https%3A%2F%2Fy.qq.com%2Fmediastyle%2Fmusic_v17%2Fsrc%2Fcss%2Fpopup_wechat.css%23wechat_redirect'
if ! wechat_connect_page="$(
    curl --disable \
        --fail \
        --silent \
        --compressed \
        --connect-timeout 10 \
        --max-time 30 \
        --retry 2 \
        --retry-delay 1 \
        --user-agent "$user_agent" \
        "$wechat_connect_url"
)"; then
    fail 'WeChat QR guide request could not reach open.weixin.qq.com'
fi
wechat_uuid="$(
    grep -Eo '/connect/qrcode/[A-Za-z0-9_-]+' <<<"$wechat_connect_page" \
        | sed -n '1{s#^/connect/qrcode/##;p;}'
)"
[[ "$wechat_uuid" =~ ^[A-Za-z0-9_-]+$ ]] \
    || fail 'WeChat QR guide did not contain a valid uuid'
unset wechat_connect_page

if ! wechat_image_description="$(
    curl --disable \
        --fail \
        --silent \
        --compressed \
        --connect-timeout 10 \
        --max-time 30 \
        --retry 2 \
        --retry-delay 1 \
        --user-agent "$user_agent" \
        --header 'Referer: https://open.weixin.qq.com/connect/qrconnect' \
        "https://open.weixin.qq.com/connect/qrcode/$wechat_uuid" \
        | file -b -
)"; then
    fail 'WeChat QR image request could not reach open.weixin.qq.com'
fi
assert_image_response 'WeChat QR guide' "$wechat_image_description"
unset wechat_uuid wechat_image_description
echo 'ok: WeChat QR uuid and image'

echo 'Checking QQ Music anonymous web contracts...'

search_payload='{"search":{"module":"music.search.SearchCgiService","method":"DoSearchForQQMusicDesktop","param":{"search_type":0,"query":"周杰伦","page_num":1,"num_per_page":3}}}'
search_response="$(request_musics 'current musics search' "$search_payload")"
assert_contract \
    'current musics search' \
    "$search_response" \
    '.code == 0
        and .search.code == 0
        and (.search.data.body.song.list | type) == "array"
        and (.search.data.body.song.list | length) > 0
        and (.search.data.body.song.list[0].mid | type) == "string"
        and (.search.data.body.song.list[0].mid | length) > 0
        and (.search.data.body.song.list[0].id | type) == "number"
        and (.search.data.body.song.list[0].type | type) == "number"
        and (.search.data.body.song.list[0].name | type) == "string"
        and (.search.data.body.song.list[0].singer | type) == "array"' \
    '{code, searchCode: .search.code, songListType: (.search.data.body.song.list | type)}'

search_song_mid="$(jq -r '.search.data.body.song.list[0].mid' <<<"$search_response")"
search_song_id="$(jq -r '.search.data.body.song.list[0].id' <<<"$search_response")"
search_song_type="$(jq -r '.search.data.body.song.list[0].type' <<<"$search_response")"
search_singer_mid="$(jq -r '.search.data.body.song.list[0].singer[0].mid' <<<"$search_response")"
[[ "$search_song_mid" =~ ^[A-Za-z0-9]+$ ]] || fail 'current musics search returned an invalid song MID'
[[ "$search_song_id" =~ ^[0-9]+$ ]] || fail 'current musics search returned an invalid numeric song ID'
[[ "$search_song_type" =~ ^[0-9]+$ ]] || fail 'current musics search returned an invalid numeric song type'
[[ "$search_singer_mid" =~ ^[A-Za-z0-9]{14}$ ]] || fail 'current musics search returned an invalid singer MID'

if ! artist_image_description="$(
    curl --disable \
        --fail \
        --silent \
        --show-error \
        --compressed \
        --connect-timeout 10 \
        --max-time 30 \
        --retry 2 \
        --retry-delay 1 \
        --user-agent "$user_agent" \
        "https://y.gtimg.cn/music/photo_new/T001R300x300M000${search_singer_mid}.jpg?max_age=2592000" \
        | file -b -
)"; then
    fail 'current singer artwork request could not reach y.gtimg.cn'
fi
assert_image_response 'current singer artwork' "$artist_image_description"
unset artist_image_description
echo 'ok: current singer artwork'

lyrics_payload="$(
    jq -cn \
        --arg mid "$search_song_mid" \
        --argjson id "$search_song_id" \
        '{
            lyricsByMID: {
                module: "music.musichallSong.PlayLyricInfo",
                method: "GetPlayLyricInfo",
                param: {songMID: $mid, trans: 1}
            },
            lyricsByID: {
                module: "music.musichallSong.PlayLyricInfo",
                method: "GetPlayLyricInfo",
                param: {songID: $id, trans: 1}
            }
        }'
)"
lyrics_response="$(request_musics 'line lyrics by MID and numeric ID' "$lyrics_payload")"
assert_contract \
    'line lyrics by MID and numeric ID' \
    "$lyrics_response" \
    '.code == 0
        and .lyricsByMID.code == 0
        and .lyricsByID.code == 0
        and (.lyricsByMID.data.lyric | type) == "string"
        and (.lyricsByMID.data.lyric | length) > 0
        and ((try (.lyricsByMID.data.lyric | @base64d)) | type) == "string"
        and (.lyricsByID.data.lyric | type) == "string"
        and (.lyricsByID.data.lyric | length) > 0
        and ((try (.lyricsByID.data.lyric | @base64d)) | type) == "string"' \
    '{code, midCode: .lyricsByMID.code, idCode: .lyricsByID.code, midLyricType: (.lyricsByMID.data.lyric | type), idLyricType: (.lyricsByID.data.lyric | type)}'

album_payload='{"comm":{"ct":24,"cv":0,"format":"json","platform":"yqq.json","uin":"0"},"album":{"module":"music.musichallAlbum.AlbumSongList","method":"GetAlbumSongList","param":{"albumMid":"000MkMni19ClKG","albumID":0,"begin":0,"num":1,"order":2}}}'
album_response="$(request_musics 'album song list' "$album_payload")"
assert_contract \
    'album song list' \
    "$album_response" \
    '.code == 0
        and .album.code == 0
        and (.album.data.totalNum | type) == "number"
        and (.album.data.songList | type) == "array"
        and (.album.data.songList | length) > 0
        and (.album.data.songList[0].songInfo.mid | type) == "string"
        and (.album.data.songList[0].songInfo.name | type) == "string"
        and (.album.data.songList[0].songInfo.singer | type) == "array"
        and (.album.data.songList[0].songInfo.album | type) == "object"' \
    '{code, albumCode: .album.code, dataType: (.album.data | type), songListType: (.album.data.songList | type)}'

artist_payload='{"comm":{"ct":24,"cv":0,"format":"json","platform":"yqq.json","uin":"0"},"songs":{"module":"musichall.song_list_server","method":"GetSingerSongList","param":{"singerMid":"0025NhlN2yWrP4","order":1,"begin":0,"num":1}},"albums":{"module":"music.musichallAlbum.AlbumListServer","method":"GetAlbumList","param":{"singerMid":"0025NhlN2yWrP4","order":0,"begin":0,"num":1,"songNumTag":0,"singerID":0}}}'
artist_response="$(request_musics 'artist songs and albums' "$artist_payload")"
assert_contract \
    'artist songs and albums' \
    "$artist_response" \
    '.code == 0
        and .songs.code == 0
        and .albums.code == 0
        and (.songs.data.totalNum | type) == "number"
        and (.songs.data.songList | type) == "array"
        and (.songs.data.songList | length) > 0
        and (.songs.data.songList[0].songInfo.mid | type) == "string"
        and (.albums.data.total | type) == "number"
        and (.albums.data.albumList | type) == "array"
        and (.albums.data.albumList | length) > 0
        and (.albums.data.albumList[0].albumMid | type) == "string"
        and (.albums.data.albumList[0].albumName | type) == "string"' \
    '{code, songsCode: .songs.code, albumsCode: .albums.code, songListType: (.songs.data.songList | type), albumListType: (.albums.data.albumList | type)}'

home_payload='{"comm":{"ct":24,"cv":0,"format":"json","platform":"yqq.json","uin":"0"},"recommend":{"module":"music.playlist.PlaylistSquare","method":"GetRecommendFeed","param":{"From":0,"Size":3}},"newSongs":{"module":"newsong.NewSongServer","method":"get_new_song_info","param":{"type":5}}}'
home_response="$(request_musics 'home recommendations and new songs' "$home_payload")"
assert_contract \
    'home recommendations and new songs' \
    "$home_response" \
    '.code == 0
        and .recommend.code == 0
        and .newSongs.code == 0
        and (.recommend.data.List | type) == "array"
        and (.recommend.data.List | length) > 0
        and (.recommend.data.List[0].Playlist.basic | type) == "object"
        and (.recommend.data.List[0].Playlist.basic.title | type) == "string"
        and ((.recommend.data.List[0].Playlist.basic.tid | type) == "number"
            or (.recommend.data.List[0].Playlist.basic.tid | type) == "string")
        and (.newSongs.data.songlist | type) == "array"
        and (.newSongs.data.songlist | length) > 0
        and (.newSongs.data.songlist[0].mid | type) == "string"
        and (.newSongs.data.songlist[0].name | type) == "string"
        and (.newSongs.data.songlist[0].singer | type) == "array"' \
    '{code, recommendCode: .recommend.code, newSongsCode: .newSongs.code, recommendListType: (.recommend.data.List | type), newSongListType: (.newSongs.data.songlist | type)}'

playlist_tid="$(jq -r '.recommend.data.List[0].Playlist.basic.tid | tostring' <<<"$home_response")"
[[ "$playlist_tid" =~ ^[0-9]+$ ]] || fail 'home recommendations returned a non-numeric playlist tid'
playlist_payload="$(
    jq -cn \
        --argjson tid "$playlist_tid" \
        '{
            playlist: {
                module: "music.srfDissInfo.aiDissInfo",
                method: "uniform_get_Dissinfo",
                param: {
                    disstid: $tid,
                    userinfo: 1,
                    tag: 1,
                    orderlist: 1,
                    song_begin: 0,
                    song_num: 3,
                    onlysonglist: 0,
                    enc_host_uin: ""
                }
            }
        }'
)"
playlist_response="$(request_musics 'current public playlist detail' "$playlist_payload")"
assert_contract \
    'current public playlist detail' \
    "$playlist_response" \
    '.code == 0
        and .playlist.code == 0
        and (.playlist.data.total_song_num | type) == "number"
        and (.playlist.data.songlist | type) == "array"
        and (.playlist.data.songlist | length) > 0
        and (.playlist.data.songlist[0].id | type) == "number"
        and (.playlist.data.songlist[0].type | type) == "number"
        and (.playlist.data.songlist[0].mid | type) == "string"' \
    '{code, playlistCode: .playlist.code, dataCode: .playlist.data.code, message: .playlist.data.msg, songListType: (.playlist.data.songlist | type)}'

playback_payload="$(
    jq -cn \
        --arg mid "$search_song_mid" \
        --argjson songType "$search_song_type" \
        '{
            playback: {
                module: "music.vkey.GetEVkey",
                method: "GetUrl",
                param: {
                    guid: "0",
                    songmid: [$mid],
                    songtype: [$songType],
                    uin: "0",
                    loginflag: 1,
                    platform: "20",
                    xcdn: 1
                }
            }
        }'
)"
playback_response="$(request_musics 'current playback authentication boundary' "$playback_payload")"
assert_contract \
    'current playback authentication boundary' \
    "$playback_response" \
    '.code == 0
        and ((.playback.code == 1000 and .playback.data == null)
            or (.playback.code == 0 and (.playback.data.midurlinfo | type) == "array"))' \
    '{code, playbackCode: .playback.code, dataType: (.playback.data | type)}'

unset search_song_mid search_song_id search_song_type search_singer_mid playlist_tid

echo 'QQ Music anonymous web contracts verified.'
