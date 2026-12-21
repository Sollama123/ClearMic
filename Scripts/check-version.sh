#!/bin/bash
# Verifies that ClearMic's version string matches across every place it is declared:
#   - App/Info.plist                    (CFBundleShortVersionString)
#   - project.yml                       (MARKETING_VERSION)
#   - Package.swift                     (CM_VERSION)
#   - Sources/CDSP/include/clearmic_dsp.h (CM_VERSION_STRING)
#
#   usage: Scripts/check-version.sh
set -euo pipefail
cd "$(dirname "$0")/.."

python3 - <<'PY'
import plistlib
import re
import sys
from pathlib import Path

with Path("App/Info.plist").open("rb") as f:
    plist_version = plistlib.load(f).get("CFBundleShortVersionString", "")

def extract(path: str, pattern: str) -> str:
    text = Path(path).read_text(encoding="utf-8")
    m = re.search(pattern, text)
    if not m:
        print(f"ERROR: could not find version pattern in {path}", file=sys.stderr)
        sys.exit(1)
    return m.group(1)

versions = {
    "App/Info.plist (CFBundleShortVersionString)": plist_version,
    "project.yml (MARKETING_VERSION)": extract("project.yml", r'MARKETING_VERSION:\s*"([^"]+)"'),
    "Package.swift (CM_VERSION)": extract("Package.swift", r'\.define\("CM_VERSION",\s*to:\s*"\\"([^"\\]+)\\""\)'),
    "Sources/CDSP/include/clearmic_dsp.h (CM_VERSION_STRING)": extract(
        "Sources/CDSP/include/clearmic_dsp.h", r'#define\s+CM_VERSION_STRING\s+"([^"]+)"'
    ),
}

unique = set(versions.values())
for label, val in versions.items():
    print(f"  {label}: {val}")

if not plist_version or len(unique) != 1:
    print("ERROR: version strings do not match across repository files.", file=sys.stderr)
    sys.exit(1)

print(f"Version OK: {plist_version}")
PY
