#!/usr/bin/env bash
set -euo pipefail

repo_root="${NOTIFDEX_REPO_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
cd "$repo_root"

if [[ $# -ne 1 ]] || [[ ! "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Usage: bash tools/bump-version.sh <major.minor.patch>" >&2
    exit 1
fi

new_version="$1"
pbxproj_path="ios/NotifdexiOS.xcodeproj/project.pbxproj"

if [[ ! -f VERSION ]]; then
    echo "Missing VERSION file at $repo_root/VERSION" >&2
    exit 1
fi
if [[ ! -f "$pbxproj_path" ]]; then
    echo "Missing Xcode project file at $repo_root/$pbxproj_path" >&2
    exit 1
fi

python3 - "$new_version" "$pbxproj_path" <<'PY'
import re
import sys
from pathlib import Path

new_ver = sys.argv[1]
pbxproj = Path(sys.argv[2])
text = pbxproj.read_text(encoding="utf-8")
updated, count = re.subn(r"(MARKETING_VERSION = )[^;]+(;)", rf"\g<1>{new_ver}\2", text)
if count < 2:
    raise SystemExit(f"Expected at least 2 MARKETING_VERSION entries in {pbxproj}, found {count}")
pbxproj.write_text(updated, encoding="utf-8")
Path("VERSION").write_text(f"{new_ver}\n", encoding="utf-8")
print(f"Updated VERSION and {count} MARKETING_VERSION entries to {new_ver}")
PY
