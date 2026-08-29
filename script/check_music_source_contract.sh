#!/usr/bin/env bash
set -euo pipefail

API_URL="${GDSTUDIO_API_URL:-https://music-api.gdstudio.xyz/api.php}"
CHECK_DIR="$(mktemp -d)"
trap 'rm -rf "$CHECK_DIR"' EXIT

request() {
  local source="$1"
  local output="$2"
  curl -sS \
    --max-time 12 \
    --user-agent "Elk/1.0" \
    --header "Accept: application/json" \
    --referer "https://music.gdstudio.xyz" \
    --get "$API_URL" \
    --data-urlencode "types=search" \
    --data-urlencode "source=$source" \
    --data-urlencode "name=Hello" \
    --data-urlencode "count=1" \
    --data-urlencode "pages=1" \
    --output "$output" \
    --write-out "%{http_code}"
}

netease_status="$(request "netease" "$CHECK_DIR/netease.json")"
test "$netease_status" = "200"
jq -e '
  type == "array" and
  length > 0 and
  .[0].source == "netease" and
  (.[0].id | type == "string") and
  (.[0].url_id | type == "string")
' "$CHECK_DIR/netease.json" >/dev/null

for source in tencent spotify; do
  status="$(request "$source" "$CHECK_DIR/$source.json")"
  test "$status" = "400"
  jq -e '
    .detail | type == "string" and test("source.*not supported"; "i")
  ' "$CHECK_DIR/$source.json" >/dev/null
done

echo "GD Studio capability contract verified: netease=enabled, tencent/spotify=disabled"
