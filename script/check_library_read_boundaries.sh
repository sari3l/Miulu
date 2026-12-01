#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

# Keep persistent objects out of long-lived presentation state. This complements
# the SQLite deletion tests; it does not attempt to typecheck arbitrary Swift.
python3 - <<'PY'
import pathlib
import re
import sys

roots = ["Miulu/Features", "Miulu/Shared", "Miulu/Playback", "Miulu/Widgets", "Miulu/CarPlay"]
forbidden = re.compile(
    r"@Query\b|\bFetchDescriptor\s*<|\.(?:entityRecord|localRecord|identityRecord)\b"
    r"|\b(?:context|modelContext)\.(?:fetch|save|insert|delete|rollback)\s*\("
)
failures = []
count = 0
for root in roots:
    for path in sorted(pathlib.Path(root).rglob("*.swift")):
        count += 1
        # Preserve newlines so a failure points at the source's actual line.
        source = re.sub(r"/\*.*?\*/", lambda m: "\n" * m[0].count("\n"), path.read_text(), flags=re.S)
        for number, line in enumerate(source.splitlines(), 1):
            code = line.split("//", 1)[0]
            if forbidden.search(code):
                failures.append(f"{path}:{number}: persistent read/write in presentation: {line.strip()}")
if failures:
    print("\n".join(failures), file=sys.stderr)
    sys.exit(1)
print(f"PASS: {count} presentation files use the library value/command boundary")
PY
