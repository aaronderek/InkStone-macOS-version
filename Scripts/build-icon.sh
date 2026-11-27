#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

output="$(mktemp -d "${TMPDIR:-/tmp}/inkstone-icon.XXXXXX")"
trap 'rm -rf -- "$output"' EXIT

deployment_target="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Resources/Info.plist)"
xcrun actool Resources/Inkstone.icon \
    --compile "$output" \
    --platform macosx \
    --target-device mac \
    --minimum-deployment-target "$deployment_target" \
    --app-icon Inkstone \
    --standalone-icon-behavior all \
    --output-partial-info-plist "$output/Info.plist" \
    --output-format human-readable-text

test -s "$output/Assets.car"
test -s "$output/Inkstone.icns"

# Keep the same artwork as the asset catalog in a PNG-backed icon family for
# system UI that requests a small, flattened application icon.
iconutil -c iconset "$output/Inkstone.icns" -o "$output/Inkstone.iconset"
python3 - "$output" <<'PY'
from pathlib import Path
from struct import pack
import sys

output = Path(sys.argv[1])
iconset = output / "Inkstone.iconset"
representations = {
    b"icp4": "16x16",
    b"ic11": "16x16@2x",
    b"icp5": "32x32",
    b"ic12": "32x32@2x",
    b"ic07": "128x128",
    b"ic13": "128x128@2x",
    b"ic08": "256x256",
    b"ic14": "256x256@2x",
    b"ic09": "512x512",
    b"ic10": "512x512@2x",
}
chunks = []
for kind, name in representations.items():
    png = (iconset / f"icon_{name}.png").read_bytes()
    if not png.startswith(b"\x89PNG\r\n\x1a\n"):
        raise SystemExit(f"Invalid icon representation: {name}")
    chunks.append(pack(">4sI", kind, len(png) + 8) + png)

payload = b"".join(chunks)
(output / "Inkstone.icns").write_bytes(pack(">4sI", b"icns", len(payload) + 8) + payload)
PY

cp "$output/Assets.car" "$output/Inkstone.icns" Resources/
