#!/usr/bin/env bash
set -euo pipefail

# Package the default wallpaper for a GitHub Release.
# Usage: bash scripts/package-release-pack.sh

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$ROOT_DIR" <<'PY'
import json
import os
from pathlib import Path
import sys
import tempfile
import zipfile

root = Path(sys.argv[1])
pack = root / "packs" / "office_2k_v1"
output = root / "dist" / "office_2k_v1.wallpaperpack.zip"

def fail(message):
    sys.exit("ERROR: " + message)

try:
    manifest = json.loads((pack / "pack.json").read_text(encoding="utf-8"))
    machine = json.loads((pack / "STATE_MACHINE.json").read_text(encoding="utf-8"))
except (OSError, ValueError) as error:
    fail(str(error))

required = [
    "pack.json", "STATE_MACHINE.json", "masks/window_glass_mask.png",
    "lighting/lights_on_add.png", "lighting/lights_off_mul.png",
    "masks/character_lighting_mask.png", "masks/character_rim_mask.png",
]
required += [f"skies/sky_{period}.jpg" for period in ("dawn", "day", "sunset", "night")]
for state in manifest["states"]:
    if state not in machine["states"]:
        fail(f"Missing state definition: {state}")
    required.append(machine["states"][state]["file"])

for relative in required:
    path = pack / relative
    if not path.is_file() or path.stat().st_size == 0:
        fail(f"Missing or empty asset: {path}. Restore the release pack before packaging.")

files = []
for directory, dirs, names in os.walk(pack):
    dirs[:] = sorted(d for d in dirs if not d.startswith(".") and not d.startswith("clips_"))
    for d in dirs:
        if (Path(directory) / d).is_symlink():
            fail(f"Symbolic links are not supported: {Path(directory) / d}")
    for name in sorted(names):
        path = Path(directory) / name
        if name == ".DS_Store" or name.startswith("._"):
            continue
        if path.is_symlink():
            fail(f"Symbolic links are not supported: {path}")
        files.append(path)

output.parent.mkdir(parents=True, exist_ok=True)
fd, temporary = tempfile.mkstemp(prefix=".package-", suffix=".zip", dir=output.parent)
os.close(fd)
try:
    with zipfile.ZipFile(temporary, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
        for path in files:
            compression = zipfile.ZIP_STORED if path.suffix.lower() in {".mp4", ".jpg", ".png"} else zipfile.ZIP_DEFLATED
            archive.write(path, Path(pack.name) / path.relative_to(pack), compress_type=compression)
    with zipfile.ZipFile(temporary) as archive:
        bad = archive.testzip()
        if bad:
            fail(f"Archive verification failed: {bad}")
    os.chmod(temporary, 0o644)
    os.replace(temporary, output)
finally:
    if os.path.exists(temporary):
        os.unlink(temporary)

print(f"Created {output} ({output.stat().st_size / 1_000_000:.2f} MB, {len(files)} files)")
PY
