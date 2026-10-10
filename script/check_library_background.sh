#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
export ELK_DELETION_PROBE_DIR="${ELK_BACKGROUND_PROBE_DIR:-$project_root/.build/database-deletion-layer/background-validation}"
export ELK_DELETION_ADDITIONAL_MAIN_SOURCE="$project_root/script/check_library_background.swift"
export ELK_DELETION_BUILD_ONLY="${ELK_BACKGROUND_BUILD_ONLY:-0}"
exec "$project_root/script/check_library_deletion.sh" "$@"
