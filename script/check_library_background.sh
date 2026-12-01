#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
export MIULU_DELETION_PROBE_DIR="${MIULU_BACKGROUND_PROBE_DIR:-$project_root/.build/database-deletion-layer/background-validation}"
export MIULU_DELETION_ADDITIONAL_MAIN_SOURCE="$project_root/script/check_library_background.swift"
export MIULU_DELETION_BUILD_ONLY="${MIULU_BACKGROUND_BUILD_ONLY:-0}"
exec "$project_root/script/check_library_deletion.sh" "$@"
