#!/usr/bin/env bash
set -euo pipefail

readonly ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly UI_LINE_LIMIT=700
readonly UI_ROOTS=(Miulu/App Miulu/DesignSystem Miulu/Features Miulu/Shared)

cd "$ROOT_DIR"

status=0

for directory in "${UI_ROOTS[@]}"; do
  if [[ ! -d "$directory" ]]; then
    echo "Required UI directory is missing: $directory" >&2
    exit 1
  fi
done

generic_buckets="$({
  find "${UI_ROOTS[@]}" -type f \
    \( -name 'Components.swift' -o -name 'Views.swift' -o -name 'Helpers.swift' \) \
    -print
})" || {
  echo "Unable to scan UI directories for generic buckets." >&2
  exit 1
}

while IFS= read -r file; do
  [[ -n "$file" ]] || continue
  echo "Generic UI bucket is not allowed: $file" >&2
  status=1
done <<< "$generic_buckets"

swift_files="$(find "${UI_ROOTS[@]}" -type f -name '*.swift' -print)" || {
  echo "Unable to scan UI directories for Swift files." >&2
  exit 1
}

while IFS= read -r file; do
  [[ -n "$file" ]] || continue
  line_count="$(wc -l < "$file" | tr -d ' ')"
  if (( line_count > UI_LINE_LIMIT )); then
    echo "UI file exceeds ${UI_LINE_LIMIT} lines (${line_count}): $file" >&2
    status=1
  fi
done <<< "$swift_files"

if (( status != 0 )); then
  exit "$status"
fi

echo "Code organization checks passed."
