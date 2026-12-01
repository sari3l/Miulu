#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-cookie-persistence.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
{
    cat <<'SWIFT'
import Foundation
actor CookieFixture {
    var cookieJar: [String: String] = [:]
    var needsCookiePersistence = false
    var sessionRevision = 0
    var hasAuthenticatedSession: Bool { cookieJar["MUSIC_U"]?.isEmpty == false }
SWIFT
    sed -n '/^    private func absorbSetCookies(/,/^    private func loadStoredSessionIfNeeded(/p' \
        "$project_root/Miulu/Services/Netease/NeteaseMusicService.swift" | sed '$d' | sed 's/private func/func/'
    sed -n '/^    private func persistCookieJar(/,/^    \/\/ MARK: - Decoding helpers/p' \
        "$project_root/Miulu/Services/Netease/NeteaseMusicService.swift" | sed '$d' | sed 's/private func/func/'
    echo '}'
} > "$probe_dir/CookieFixture.swift"
xcrun swiftc -O -parse-as-library -swift-version 6 -strict-concurrency=complete \
    "$probe_dir/CookieFixture.swift" "$project_root/script/check_netease_cookie_persistence.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
